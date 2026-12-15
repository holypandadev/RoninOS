#include "notifier.h"
#include <QTimer>
#include <QPointer>

#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusReply>

namespace {
const QString kService = QStringLiteral("org.freedesktop.Notifications");
const QString kPath = QStringLiteral("/org/freedesktop/Notifications");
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
    QDBusMessage msg = QDBusMessage::createMethodCall(kService, kPath, kService, QStringLiteral("Notify"));
    msg << QStringLiteral("RoninHub") << uint(0) << QStringLiteral("org.roninos.Hub") << title << bodyText(body, capabilities())
        << actions(actionLabel)
        << QVariantMap{{QStringLiteral("desktop-entry"), QStringLiteral("org.roninos.Hub")}, {QStringLiteral("urgency"), QVariant::fromValue(uchar(1))}}
        << int(0);  // stays until the user closes it
    ++m_sending;
    QPointer<QDBusPendingCallWatcher> watcher = new QDBusPendingCallWatcher(QDBusConnection::sessionBus().asyncCall(msg), this);
    auto answered = [this, watcher, onAction = std::move(onAction)] {
        if (!watcher || watcher->property("answered").toBool())
            return;
        watcher->setProperty("answered", true);
        QDBusPendingReply<uint> reply = *watcher;
        watcher->deleteLater();
        --m_sending;
        if (reply.isValid())
            m_actions.insert(reply.value(), onAction);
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
