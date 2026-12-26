#include "notifier.h"
#include <QTimer>
#include <QPointer>

#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusReply>
#include <QDir>
#include <QFile>
#include <QStandardPaths>

namespace {
const QString kService = QStringLiteral("org.freedesktop.Notifications");
const QString kPath = QStringLiteral("/org/freedesktop/Notifications");

// The "Updates available" sent and maybe still on screen, an empty file each: "<number>_<server>" (a
// name that starts with ":", as the server's, is a resource to Qt, and never deleted). The
// check that sent one waits an hour, no more; the notice stays, and RoninHub's window closes it. The
// server is its name on this bus, never given twice: one started again counts from the start.
QString updatesNoticesDir() { return QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation) + QStringLiteral("/roninhub/updates-notices"); }

QString serverName()
{
    const QDBusConnection bus = QDBusConnection::sessionBus();
    return bus.interface() ? bus.interface()->serviceOwner(kService).value() : QString();
}

// Whether RoninHub's window has the Updates page in view and will show them there. One that doesn't
// answer doesn't show them either.
bool windowTakesUpdates()
{
    QDBusMessage ask = QDBusMessage::createMethodCall(QStringLiteral("org.roninos.Hub"), QStringLiteral("/org/roninos/Hub"),
                                                      QStringLiteral("org.roninos.Hub"), QStringLiteral("UpdatesFound"));
    ask.setAutoStartService(false);
    const QDBusReply<bool> taken = QDBusConnection::sessionBus().call(ask, QDBus::Block, 5000);
    return taken.isValid() && taken.value();
}
}  // namespace

DesktopNotifier::DesktopNotifier(QObject *parent) : QObject(parent)
{
    QDBusConnection::sessionBus().connect(kService, kPath, kService, QStringLiteral("ActionInvoked"), this,
                                          SLOT(actionInvoked(uint, QString)));
    QDBusConnection::sessionBus().connect(kService, kPath, kService, QStringLiteral("NotificationClosed"), this, SLOT(closed(uint, uint)));
}

QStringList DesktopNotifier::actions(const QString &actionLabel)
{
    if (actionLabel == QLatin1String("Restart now"))
        return {QStringLiteral("restart"), actionLabel, QStringLiteral("later"), QStringLiteral("Later")};
    // clicking the notice does what its button says
    return {QStringLiteral("default"), actionLabel};
}

// A server that reads markup in the body would draw tags in a name from outside; one that doesn't
// would show the escapes. The spec's capability says which.
QString DesktopNotifier::bodyText(const QString &body, const QStringList &capabilities)
{
    return capabilities.contains(QLatin1String("body-markup")) ? body.toHtmlEscaped() : body;
}

QStringList DesktopNotifier::capabilities()
{
    if (!m_capabilitiesKnown) {
        QDBusMessage msg = QDBusMessage::createMethodCall(kService, kPath, kService, QStringLiteral("GetCapabilities"));
        QDBusReply<QStringList> reply = QDBusConnection::sessionBus().call(msg, QDBus::Block, 2000);
        m_capabilitiesKnown = reply.isValid();
        // not known: escaped, so no markup can get through
        m_capabilities = reply.isValid() ? reply.value() : QStringList{QStringLiteral("body-markup")};
    }
    return m_capabilities;
}

void DesktopNotifier::notify(const QString &title, const QString &body, const QString &actionLabel, std::function<void()> onAction)
{
    send(title, body, actionLabel, std::move(onAction), {});
}

void DesktopNotifier::notifyUpdates(const QString &body, std::function<void()> onAction)
{
    if (windowTakesUpdates())
        return;
    send(QStringLiteral("Updates available"), body, QStringLiteral("Open Updates"), std::move(onAction), [](uint id) {
        QDir().mkpath(updatesNoticesDir());
        QFile note(updatesNoticesDir() + QStringLiteral("/%1_%2").arg(id).arg(serverName()));
        if (note.open(QIODevice::WriteOnly))
            note.close();
        windowTakesUpdates();   // opened while the notice was on its way: it closes it now
    });
}

bool DesktopNotifier::closeUpdates()
{
    QDir dir(updatesNoticesDir());
    const QStringList notes = dir.entryList(QDir::Files);
    if (notes.isEmpty())
        return false;
    const QString server = serverName();
    bool any = false;
    for (const QString &note : notes) {
        dir.remove(note);
        if (server.isEmpty() || note.section(QLatin1Char('_'), 1) != server)
            continue;
        QDBusMessage msg = QDBusMessage::createMethodCall(kService, kPath, kService, QStringLiteral("CloseNotification"));
        msg << note.section(QLatin1Char('_'), 0, 0).toUInt();
        QDBusConnection::sessionBus().asyncCall(msg);   // one the person closed already is no error worth knowing
        any = true;
    }
    return any;
}

void DesktopNotifier::send(const QString &title, const QString &body, const QString &actionLabel, std::function<void()> onAction,
                           std::function<void(uint id)> onShown)
{
    QDBusMessage msg = QDBusMessage::createMethodCall(kService, kPath, kService, QStringLiteral("Notify"));
    msg << QStringLiteral("RoninHub") << uint(0) << QStringLiteral("org.roninos.Hub") << title << bodyText(body, capabilities())
        << actions(actionLabel)
        << QVariantMap{{QStringLiteral("desktop-entry"), QStringLiteral("org.roninos.Hub")}, {QStringLiteral("urgency"), QVariant::fromValue(uchar(1))}}
        << int(0);  // stays until the user closes it
    ++m_sending;
    QPointer<QDBusPendingCallWatcher> watcher = new QDBusPendingCallWatcher(QDBusConnection::sessionBus().asyncCall(msg), this);
    auto answered = [this, watcher, onAction = std::move(onAction), onShown = std::move(onShown)] {
        if (!watcher || watcher->property("answered").toBool())
            return;
        watcher->setProperty("answered", true);
        QDBusPendingReply<uint> reply = *watcher;
        watcher->deleteLater();
        --m_sending;
        if (reply.isValid()) {
            m_actions.insert(reply.value(), onAction);
            if (onShown)
                onShown(reply.value());
        }
        settleIfDone();
    };
    connect(watcher, &QDBusPendingCallWatcher::finished, this, answered);
    // with no session bus the call has already failed, and finished() never comes
    if (watcher->isFinished())
        QTimer::singleShot(0, this, answered);
}

void DesktopNotifier::actionInvoked(uint id, const QString &action)
{
    if (!m_actions.contains(id))
        return;
    const auto run = m_actions.take(id);
    if (run && (action == QLatin1String("restart") || action == QLatin1String("default")))
        run();
    settleIfDone();
}

void DesktopNotifier::settleIfDone()
{
    if (!waiting())
        emit settled();
}

void DesktopNotifier::closed(uint id, uint)
{
    if (m_actions.remove(id))
        settleIfDone();
}
