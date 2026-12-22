#include "windowbus.h"

#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusMessage>
#include <QStringList>
#include <QWindow>

#include "commands.h"

namespace {
const QString service = QStringLiteral("org.roninos.Hub");
const QString path = QStringLiteral("/org/roninos/Hub");
} // namespace

bool isLaunchPage(const QString &page)
{
    static const QStringList pages = {QStringLiteral("discover"), QStringLiteral("library"), QStringLiteral("updates"),
                                      QStringLiteral("desktop"), QStringLiteral("drivers"), QStringLiteral("disks"), QStringLiteral("settings"),
                                      QStringLiteral("about")};
    return pages.contains(page);
}

QString pageArgument(const QStringList &args)
{
    const qsizetype i = args.indexOf(QStringLiteral("--page"));
    return i < 0 ? QString() : args.value(i + 1);
}

WindowBus::WindowBus(QWindow *window) : QObject(window), m_window(window) {}

QString WindowBus::page() const { return m_window->property("page").toString(); }

void WindowBus::setPage(const QString &page)
{
    if (isLaunchPage(page))
        m_window->setProperty("page", page);
}

bool WindowBus::claim()
{
    QDBusConnection bus = QDBusConnection::sessionBus();
    if (!bus.isConnected())
        return false;
    if (!bus.registerService(service))
        return false;
    return bus.registerObject(path, this, QDBusConnection::ExportAllSlots | QDBusConnection::ExportAllProperties);
}

void WindowBus::Show(const QString &page, const QString &activationToken)
{
    setPage(page);
    // On Wayland a window may only take the focus with the token of the launch that asked.
    if (!activationToken.isEmpty())
        qputenv("XDG_ACTIVATION_TOKEN", activationToken.toUtf8());
    bringForward(m_window);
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

bool showInRunning(const QString &page)
{
    QDBusConnection bus = QDBusConnection::sessionBus();
    if (!bus.isConnected() || !bus.interface() || !bus.interface()->isServiceRegistered(service))
        return false;
    QDBusMessage call = QDBusMessage::createMethodCall(service, path, service, QStringLiteral("Show"));
    call << page << qEnvironmentVariable("XDG_ACTIVATION_TOKEN");
    return bus.call(call, QDBus::Block, 10000).type() == QDBusMessage::ReplyMessage;
}
