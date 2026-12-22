#include "systeminfo.h"

#include <QFile>
#include <QFutureWatcher>
#include <QRegularExpression>
#include <QSysInfo>
#include <QtConcurrent/QtConcurrentRun>

#include "backends.h"
#include "boundedrun.h"
#include "gpu.h"

namespace {

QVariantMap row(const char *name, const QString &value)
{
    return {{QStringLiteral("name"), QString::fromLatin1(name)},
            {QStringLiteral("value"), value.isEmpty() ? QStringLiteral("Not available") : value},
            {QStringLiteral("known"), !value.isEmpty()}};
}

// VERSION from os-release: a shell assignment, quoted when it has spaces.
QString osVersion(const QString &osRelease)
{
    static const QRegularExpression line(QStringLiteral("^VERSION=([\"']?)(.*)\\1\\s*$"), QRegularExpression::MultilineOption);
    return line.match(osRelease).captured(2).trimmed();
}

// "Hyprland 0.57.2 built from branch ...": the first line of both programs' answer.
QString hyprlandVersion(const QString &text)
{
    static const QRegularExpression first(QStringLiteral("^Hyprland v?(\\d\\S*)"));
    return first.match(text).captured(1);
}

// Hyprland started from a console has XDG_SESSION_TYPE=tty and DISPLAY set for XWayland: WAYLAND_DISPLAY decides.
QString platform(const SystemReading &r)
{
    if (!r.waylandDisplay.isEmpty() || r.sessionType == QLatin1String("wayland"))
        return QStringLiteral("Wayland");
    if (r.sessionType == QLatin1String("x11") || !r.display.isEmpty())
        return QStringLiteral("X11");
    return {};
}

// "Intel(R) Core(TM) i9-9900K CPU @ 3.60GHz" → "Intel Core i9-9900K"; "AMD Ryzen 7 5800X 8-Core Processor" → "AMD Ryzen 7 5800X".
QString processor(const QString &cpuinfo)
{
    static const QRegularExpression model(QStringLiteral("^model name\\s*:\\s*(.*)$"), QRegularExpression::MultilineOption);
    static const QRegularExpression marks(QStringLiteral("\\((?:R|TM)\\)"), QRegularExpression::CaseInsensitiveOption);
    static const QRegularExpression tail(QStringLiteral("(?: CPU)? @ .*$| \\d+-Core Processor$| w/ Radeon.*$"));
    return model.match(cpuinfo).captured(1).remove(marks).simplified().remove(tail);
}

// The kernel keeps some memory for itself (32 GB reads as 31.3): the size sold when it is that close,
// the real figure when it isn't (memory shared with the graphics chip).
QString memory(const QString &meminfo)
{
    static const QRegularExpression total(QStringLiteral("^MemTotal:\\s*(\\d+) kB"), QRegularExpression::MultilineOption);
    const double gb = total.match(meminfo).captured(1).toDouble() / (1024 * 1024);
    if (gb <= 0)
        return {};
    for (int size : {1, 2, 3, 4, 6, 8, 12, 16, 20, 24, 32, 40, 48, 64, 80, 96, 128, 192, 256, 384, 512, 768, 1024})
        if (gb <= size && gb >= size * 0.93)
            return QStringLiteral("%1 GB").arg(size);
    return QStringLiteral("%1 GB").arg(gb, 0, 'f', 1);
}

// One per line, named as on the Drivers page.
QString graphics(const QString &lspci)
{
    QStringList out;
    for (const Gpu &g : parseLspci(lspci)) {
        QString name = g.name;
        // the id list doesn't name it: "Device", "AMD Device"
        if (g.vendor != QLatin1String("other") && (name == QLatin1String("Device") || name.endsWith(QLatin1String(" Device"))))
            name = (g.vendor == QLatin1String("nvidia") ? QStringLiteral("NVIDIA") : name.section(QLatin1Char(' '), 0, 0)) + QStringLiteral(" graphics card");
        out << name;
    }
    return out.join(QLatin1Char('\n'));
}

// What the maker wrote in the board, or nothing for the filler that boards sold alone come with.
QString dmi(const QString &text)
{
    static const QRegularExpression filler(QStringLiteral("^(?:to be filled by o\\.?e\\.?m\\.?|system (?:manufacturer|product name|version)|default(?: string)?"
                                                          "|not (?:applicable|specified|available)|none|n/a|unknown|undefined|invalid|empty|o\\.?e\\.?m\\.?|x\\.x|0+|[\\W_]*)$"),
                                           QRegularExpression::CaseInsensitiveOption);
    const QString t = text.simplified();
    return filler.match(t).hasMatch() ? QString() : t;
}

QString manufacturer(const QString &vendor)
{
    static const QRegularExpression company(QStringLiteral(",? (?:Co\\.?, ?Ltd\\.?|Inc\\.?|Ltd\\.?|Corp\\.?|Corporation)$"), QRegularExpression::CaseInsensitiveOption);
    return dmi(vendor).remove(company);
}

QString readFile(const char *variable, const QString &path, const QString &name = {})
{
    const QString moved = qEnvironmentVariable(variable);
    QFile f((moved.isEmpty() ? path : moved) + name);
    return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.read(1 << 20)) : QString();
}

QString ask(const QString &program, const QString &argument)
{
    int code = -1;
    const QByteArray out = boundedRun(program, {argument}, 2000, 64 * 1024, &code);
    return code == 0 ? QString::fromUtf8(out) : QString();
}

} // namespace

QVariantList softwareRows(const SystemReading &r)
{
    QString hyprland = hyprlandVersion(r.hyprctl);
    if (hyprland.isEmpty()) {
        hyprland = hyprlandVersion(r.hyprland);
        if (!hyprland.isEmpty())
            hyprland += QStringLiteral(" (not running)");
    }
    return {row("RoninOS version", osVersion(r.osRelease)), row("Kernel version", r.kernel), row("Hyprland version", hyprland),
            row("Graphics platform", platform(r))};
}

QVariantList hardwareRows(const SystemReading &r)
{
    return {row("Processor", processor(r.cpuinfo)), row("RAM", memory(r.meminfo)), row("GPU", graphics(r.lspci)),
            row("Manufacturer", manufacturer(r.vendor)), row("Product name", dmi(r.product)), row("System version", dmi(r.productVersion))};
}

SystemReading readSystem(IMachine *machine)
{
    SystemReading r;
    r.osRelease = readFile("RONINHUB_OS_RELEASE", QStringLiteral("/etc/os-release"));
    r.kernel = QSysInfo::kernelVersion();
    r.hyprctl = ask(QStringLiteral("hyprctl"), QStringLiteral("version"));
    if (r.hyprctl.isEmpty())
        r.hyprland = ask(QStringLiteral("Hyprland"), QStringLiteral("--version"));
    r.waylandDisplay = qEnvironmentVariable("WAYLAND_DISPLAY");
    r.sessionType = qEnvironmentVariable("XDG_SESSION_TYPE");
    r.display = qEnvironmentVariable("DISPLAY");
    r.cpuinfo = readFile("RONINHUB_CPUINFO", QStringLiteral("/proc/cpuinfo"));
    r.meminfo = readFile("RONINHUB_MEMINFO", QStringLiteral("/proc/meminfo"));
    r.lspci = machine->lspci();
    const QString board = QStringLiteral("/sys/class/dmi/id");
    r.vendor = readFile("RONINHUB_DMI", board, QStringLiteral("/sys_vendor"));
    r.product = readFile("RONINHUB_DMI", board, QStringLiteral("/product_name"));
    r.productVersion = readFile("RONINHUB_DMI", board, QStringLiteral("/product_version"));
    return r;
}

SystemInfo::SystemInfo(std::function<SystemReading()> read, QObject *parent)
    : QObject(parent), m_read(std::move(read)), m_watcher(new QFutureWatcher<SystemReading>(this)),
      m_software(softwareRows({})), m_hardware(hardwareRows({}))
{
    // until the first reading: the rows, with nothing in them, so the page doesn't jump when it comes
    for (QVariantList *rows : {&m_software, &m_hardware})
        for (QVariant &v : *rows) {
            QVariantMap m = v.toMap();
            m[QStringLiteral("value")] = QString();
            v = m;
        }
    connect(m_watcher, &QFutureWatcherBase::finished, this, [this] {
        const SystemReading r = m_watcher->result();
        m_software = softwareRows(r);
        m_hardware = hardwareRows(r);
        emit changed();
    });
}

void SystemInfo::refresh()
{
    if (!m_watcher->isRunning())
        m_watcher->setFuture(QtConcurrent::run(m_read));
}
