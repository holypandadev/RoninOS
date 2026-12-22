#pragma once
#include <QObject>
#include <QString>
#include <QVariantList>
#include <functional>

struct IMachine;
template <typename T> class QFutureWatcher;

// What the PC answered, as it came. Everything is readable without being root.
struct SystemReading {
    QString osRelease;       // /etc/os-release
    QString kernel;          // uname -r
    QString hyprctl;         // `hyprctl version`: the running Hyprland; empty when it didn't answer
    QString hyprland;        // `Hyprland --version`: the installed one, asked only when the running one didn't answer
    QString waylandDisplay, sessionType, display;  // WAYLAND_DISPLAY, XDG_SESSION_TYPE, DISPLAY
    QString cpuinfo, meminfo;                      // /proc
    QString lspci;                                 // `lspci -nnk`
    QString vendor, product, productVersion;       // /sys/class/dmi/id
};

// The page's rows: {name, value, known}. An unreadable or filler value says "Not available" (known: false).
QVariantList softwareRows(const SystemReading &r);
QVariantList hardwareRows(const SystemReading &r);

// Asks this PC. Takes up to a few seconds when lspci or Hyprland hangs: never on the window's thread.
// RONINHUB_DMI, RONINHUB_CPUINFO, RONINHUB_MEMINFO and RONINHUB_OS_RELEASE read other files, for
// screenshots and tests.
SystemReading readSystem(IMachine *machine);

// The "About this System" page.
class SystemInfo : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QVariantList software READ software NOTIFY changed)
    Q_PROPERTY(QVariantList hardware READ hardware NOTIFY changed)
public:
    explicit SystemInfo(std::function<SystemReading()> read, QObject *parent = nullptr);

    QVariantList software() const { return m_software; }
    QVariantList hardware() const { return m_hardware; }
    // Reads again in the background; does nothing while a reading is on its way.
    Q_INVOKABLE void refresh();

signals:
    void changed();

private:
    std::function<SystemReading()> m_read;
    QFutureWatcher<SystemReading> *m_watcher;
    QVariantList m_software, m_hardware;
};
