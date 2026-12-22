#include "windowbus.h"

#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusMessage>
#include <QStringList>
#include <QWindow>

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
    m_window->show();
    m_window->raise();
    m_window->requestActivate();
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
