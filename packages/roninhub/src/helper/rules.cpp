#include "rules.h"

#include <QDateTime>
#include <QFileInfo>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <QStringList>

bool validPackageName(const QString &name)
{
    static const QRegularExpression re(QStringLiteral("^[a-z0-9][a-z0-9+.-]{1,99}$"));
    return re.match(name).hasMatch();
}

QSet<QString> protectedPackages()
{
    return {
        QStringLiteral("roninos-desktop"), QStringLiteral("roninde"), QStringLiteral("roninhub"), QStringLiteral("roninos-branding"),
        QStringLiteral("roninos-archive-keyring"), QStringLiteral("systemd"), QStringLiteral("systemd-sysv"), QStringLiteral("apt"),
        QStringLiteral("dpkg"), QStringLiteral("hyprland"), QStringLiteral("quickshell"), QStringLiteral("polkitd"),
        QStringLiteral("flatpak"), QStringLiteral("network-manager"), QStringLiteral("pipewire"), QStringLiteral("sudo"),
        QStringLiteral("linux-image-amd64"), QStringLiteral("grub-efi-amd64"), QStringLiteral("shim-signed"),
    };
}

RemovalVerdict checkRemoval(const QString &simulation, const QSet<QString> &protectedNames, const QSet<QString> &importantPackages)
{
    static const QRegularExpression remv(QStringLiteral("^Remv (\\S+)"), QRegularExpression::MultilineOption);
    QStringList removed;
    for (auto it = remv.globalMatch(simulation); it.hasNext();)
        removed << it.next().captured(1).section(QLatin1Char(':'), 0, 0);  // drop any :arch
    if (removed.isEmpty())
        return {false, QStringLiteral("This app isn't installed.")};
    for (const QString &p : removed) {
        if (protectedNames.contains(p) || importantPackages.contains(p) || p.startsWith(QLatin1String("linux-image-")))
            return {false, QStringLiteral("Removing this would also remove parts of RoninOS.")};
    }
    return {true, {}};
}

std::optional<AptProgress> parseAptStatus(const QString &line, AptMode mode)
{
    const QStringList f = line.split(QLatin1Char(':'));
    if (f.size() < 4)
        return std::nullopt;
    bool ok = false;
    const double value = f.at(2).toDouble(&ok);
    if (!ok)
        return std::nullopt;
    const int pct = qBound(0, int(value), 100);
    if (f.at(0) == QLatin1String("dlstatus"))
        // Downloading is the first half of an install, all of a download-only run.
        return AptProgress{mode == AptMode::DownloadOnly ? pct : pct / 2, QStringLiteral("Downloading")};
    if (f.at(0) == QLatin1String("pmstatus")) {
        if (mode == AptMode::Remove)
            return AptProgress{pct, QStringLiteral("Removing")};
        return AptProgress{50 + pct / 2, QStringLiteral("Installing")};
    }
    return std::nullopt;
}

QStringList aptInstallArgs(const QString &name)
{
    return {QStringLiteral("-y"), QStringLiteral("install"), QStringLiteral("--no-remove"), QStringLiteral("--"), name};
}

QString helperInstance()
{
    static const QString token = QString::number(QRandomGenerator::system()->generate64(), 16);
    return token;
}

QString jobId(const QString &instance, quint64 n) { return instance + QLatin1Char('-') + QString::number(n); }

QString upgradesStamp(const QString &aptListsDir, const QString &statusFile)
{
    // apt renames fresh lists into the directory, which bumps its time; dpkg rewrites its status file.
    auto stamp = [](const QString &path) {
        const QFileInfo fi(path);
        return QString::number(fi.lastModified().toMSecsSinceEpoch()) + QLatin1Char('/') + QString::number(fi.size());
    };
    return stamp(aptListsDir) + QLatin1Char(' ') + stamp(statusFile);
}
