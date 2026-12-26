#include "windowbus.h"

#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusError>
#include <QDBusMessage>
#include <QDir>
#include <QElapsedTimer>
#include <QEvent>
#include <QMetaMethod>
#include <QMetaProperty>
#include <QStringList>
#include <QThread>
#include <QWindow>
#include <utility>

#include "commands.h"
#include "notifier.h"

namespace {
const QString service = QStringLiteral("org.roninos.Hub");
const QString path = QStringLiteral("/org/roninos/Hub");
} // namespace

bool isLaunchPage(const QString &page)
{
    static const QStringList pages = {QStringLiteral("discover"), QStringLiteral("library"), QStringLiteral("updates"),
                                      QStringLiteral("desktop"), QStringLiteral("drivers"), QStringLiteral("disks"), QStringLiteral("settings"),
                                      QStringLiteral("about"), QStringLiteral("extras")};
    return pages.contains(page);
}

QString pageArgument(const QStringList &args)
{
    const qsizetype i = args.indexOf(QStringLiteral("--page"));
    return i < 0 ? QString() : args.value(i + 1);
}

WindowBus::WindowBus(QWindow *window) : QObject(window), m_window(window)
{
    window->installEventFilter(this);
    const QMetaObject *shown = window->metaObject();
    if (const int i = shown->indexOfProperty("updatesShown"); i >= 0)
        connect(window, shown->property(i).notifySignal(), this, metaObject()->method(metaObject()->indexOfSlot("look()")));
}

// On screen, with the focus or not. A window on another desktop, minimized (a hidden desktop) or under a
// full screen one isn't exposed: Hyprland tells it so.
bool WindowBus::updatesInView() const { return m_window->isExposed() && m_window->property("updatesShown").toBool(); }

// An "Updates available" still on screen would cover the page's own buttons.
void WindowBus::look()
{
    if (!m_listening)
        return;
    const bool before = std::exchange(m_updatesInView, updatesInView());
    if (m_updatesInView && !before && DesktopNotifier::closeUpdates())
        emit updatesFound();
}

bool WindowBus::UpdatesFound()
{
    if (!updatesInView())
        return false;
    DesktopNotifier::closeUpdates();
    emit updatesFound();
    return true;
}

bool WindowBus::eventFilter(QObject *watched, QEvent *event)
{
    if (watched == m_window && event->type() == QEvent::Expose)
        look();
    return QObject::eventFilter(watched, event);
}

QString WindowBus::page() const { return m_window->property("page").toString(); }

void WindowBus::setPage(const QString &page)
{
    if (isLaunchPage(page))
        m_window->setProperty("page", page);
}

bool WindowBus::listen()
{
    m_listening = true;
    look();
    QDBusConnection bus = QDBusConnection::sessionBus();
    return bus.isConnected() && bus.registerObject(path, this, QDBusConnection::ExportAllSlots | QDBusConnection::ExportAllProperties);
}

void WindowBus::Show(const QString &page, const QString &activationToken)
{
    setPage(page);
    bringForward(activationToken);
}

void WindowBus::OpenFile(const QString &path, const QString &activationToken)
{
    if (QDir::isAbsolutePath(path)) {
        emit fileOpened(path);
        m_window->setProperty("page", QStringLiteral("file"));
    }
    bringForward(activationToken);
}

void WindowBus::bringForward(const QString &activationToken)
{
    // On Wayland a window may only take the focus with the token of the launch that asked.
    if (!activationToken.isEmpty())
        qputenv("XDG_ACTIVATION_TOKEN", activationToken.toUtf8());
    ::bringForward(m_window);
}

void bringForward(QWindow *window)
{
    // Not show(): that also asks to leave maximized, and Hyprland, which tells every window it is
    // maximized, takes it as a request to switch.
    if (window->windowStates() & Qt::WindowMinimized)
        window->setWindowStates(window->windowStates() & ~Qt::WindowMinimized);
    window->setVisible(true);
    // Hyprland gives no app the focus it asks for (misc:focus_on_activate is off), and RoninOS keeps
    // minimized windows on a hidden workspace: hyprctl gets it, and the window comes back. The focus
    // alone leaves a floating window behind the others. One that has it isn't given it again: that
    // moves the mouse.
    if (qEnvironmentVariableIsSet("HYPRLAND_INSTANCE_SIGNATURE")) {
        QString ask = QStringLiteral("dispatch hl.dsp.window.alter_zorder({ mode = \"top\", window = \"class:org.roninos.Hub\" })");
        if (!window->isActive())
            ask.prepend(QStringLiteral("dispatch hl.dsp.focus({ window = \"class:org.roninos.Hub\" }) ; "));
        ProcessCommands().start(QStringLiteral("hyprctl"), {QStringLiteral("--batch"), ask});
    }
    window->raise();
    window->requestActivate();
}

bool claimWindow(const QString &page, const QString &file)
{
    QDBusConnection bus = QDBusConnection::sessionBus();
    if (!bus.isConnected() || !bus.interface())
        return true;
    QDBusMessage call = QDBusMessage::createMethodCall(service, path, service, file.isEmpty() ? QStringLiteral("Show") : QStringLiteral("OpenFile"));
    call << (file.isEmpty() ? page : file) << qEnvironmentVariable("XDG_ACTIVATION_TOKEN");
    QElapsedTimer waited;
    waited.start();
    while (!bus.registerService(service)) {
        const QDBusMessage reply = bus.call(call, QDBus::Block, 20000);
        if (reply.type() == QDBusMessage::ReplyMessage)
            return false;
        switch (QDBusError(reply).type()) {
        case QDBusError::NoReply:
        case QDBusError::Timeout:
        case QDBusError::TimedOut:
            if (bus.interface()->isServiceRegistered(service))
                return false;   // busy: the call waits for it, and a second window would not help
            break;              // it closed before it saw the call
        case QDBusError::UnknownMethod:
            return true;        // an older RoninHub, open since before an update: it takes no files
        default:
            break;              // still starting, or just gone
        }
        if (waited.hasExpired(30000))
            return true;
        QThread::msleep(100);
    }
    return true;
}

void releaseWindow() { QDBusConnection::sessionBus().unregisterService(service); }
