#include "rules.h"

#include <cerrno>

#include <QDateTime>
#include <QDir>
#include <QFileInfo>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <QStringList>
#include <QVersionNumber>

bool validPackageName(const QString &name)
{
    static const QRegularExpression re(QStringLiteral("\\A[a-z0-9][a-z0-9+.-]{1,99}\\z"));
    return re.match(name).hasMatch();
}

bool validUpgradeName(const QString &name)
{
    // dpkg's architecture names: lower-case letters and digits, joined by single hyphens (i386, armhf, x32)
    static const QRegularExpression arch(QStringLiteral("\\A[a-z0-9]+(-[a-z0-9]+)*\\z"));
    const qsizetype colon = name.indexOf(QLatin1Char(':'));
    if (colon < 0)
        return validPackageName(name);
    const QString a = name.mid(colon + 1);
    return validPackageName(name.left(colon)) && a.size() <= 16 && arch.match(a).hasMatch();
}

QString chosenUpdatesProblem(const QStringList &names)
{
    if (names.size() > kMaxChosenUpdates)
        return QStringLiteral("Too many updates were chosen.");
    for (const QString &name : names)
        if (!validUpgradeName(name))
            return QStringLiteral("%1 is not a valid package name.").arg(name);
    return {};
}

QSet<QString> protectedPackages()
{
    return {
        QStringLiteral("roninos-desktop"), QStringLiteral("roninos-session"), QStringLiteral("dms"), QStringLiteral("roninhub"), QStringLiteral("roninos-branding"),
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

FileVerdict checkDebFile(const QHash<QString, QString> &fields, const QStringList &archs, const QSet<QString> &protectedNames,
                         const QSet<QString> &importantPackages)
{
    const QString name = fields.value(QStringLiteral("Package"));
    const QString arch = fields.value(QStringLiteral("Architecture"));
    if (!validPackageName(name) || arch.isEmpty())
        return {false, QStringLiteral("InvalidFile"), QStringLiteral("This file isn't a valid package."), {}};
    if (arch != QLatin1String("all") && !archs.contains(arch))
        return {false, QStringLiteral("WrongArch"), QStringLiteral("This package is for another kind of computer (%1).").arg(arch), name};
    if (protectedNames.contains(name) || importantPackages.contains(name) || name.startsWith(QLatin1String("linux-image-")))
        return {false, QStringLiteral("ReplacesSystem"), QStringLiteral("This file would replace part of RoninOS."), name};
    return {true, {}, {}, name};
}

QString checkCallerFile(const CallerFile &file, uint callerUid)
{
    if (!file.regular)
        return QStringLiteral("This isn't a file RoninHub can install.");
    if (callerUid != 0 && file.owner != callerUid && !(file.mode & 0004))
        return QStringLiteral("You can't read this file.");
    if (file.size > qint64(2) << 30)
        return QStringLiteral("This file is too big to be a package.");
    return {};
}

QList<QStringList> driverSteps(const QString &driver, const QString &prefsWithout580)
{
    // Installs never remove packages, so the other branch's meta packages (and the 580 pin, which
    // would keep apt off 620) go in a run of their own; the driver's own packages stay until the new
    // branch replaces them. Before that removal, the new branch is downloaded: a download that fails
    // (no internet) has removed nothing, and the installs after it need no network.
    // purge, not remove: the 580 pin is a configuration file, which remove leaves in place
    const QStringList remove{QStringLiteral("-y"), QStringLiteral("purge"), QStringLiteral("--")};
    if (driver == QLatin1String("nvidia"))
        // 580's closed kernel modules conflict with 620's open ones: they go in the same run. The
        // download plans as apt will once the pin is gone, so without it.
        return {{QStringLiteral("-y"), QStringLiteral("-d"), QStringLiteral("-o"), QStringLiteral("Dir::Etc::PreferencesParts=") + prefsWithout580,
                 QStringLiteral("install"), QStringLiteral("--"), QStringLiteral("roninos-nvidia")},
                remove + QStringList{QStringLiteral("roninos-nvidia-legacy"), QStringLiteral("roninos-nvidia-legacy-pin"),
                                     QStringLiteral("nvidia-kernel-dkms")},
                aptInstallArgs(QStringLiteral("roninos-nvidia"))};
    // apt picks the older branch only once the pin package is installed: pin first; from 620 that
    // is a downgrade.
    if (driver == QLatin1String("nvidia-legacy"))
        // likewise 620's open kernel modules and its power daemon, which 580 lacks. With the pin in,
        // removing them makes apt take the 620 packages that stay (the X driver) down to 580, from
        // the download just made.
        return {aptInstallArgs(QStringLiteral("roninos-nvidia-legacy-pin")),
                {QStringLiteral("-y"), QStringLiteral("-d"), QStringLiteral("install"), QStringLiteral("--allow-downgrades"),
                 QStringLiteral("--"), QStringLiteral("roninos-nvidia-legacy")},
                QStringList{QStringLiteral("-y"), QStringLiteral("purge"), QStringLiteral("--allow-downgrades"), QStringLiteral("--"),
                            QStringLiteral("roninos-nvidia"), QStringLiteral("nvidia-kernel-open-dkms"), QStringLiteral("nvidia-powerd")},
                {QStringLiteral("-y"), QStringLiteral("install"), QStringLiteral("--no-remove"), QStringLiteral("--allow-downgrades"),
                 QStringLiteral("--"), QStringLiteral("roninos-nvidia-legacy")}};
    return {};
}

bool preferencesWithout580Pin(const QString &etcDir, const QString &outDir)
{
    QDir(outDir).removeRecursively();
    if (!QDir().mkpath(outDir))
        return false;
    for (const QFileInfo &f : QDir(etcDir).entryInfoList(QDir::Files | QDir::System | QDir::NoDotAndDotDot)) {
        if (f.fileName() == QLatin1String("roninos-nvidia-legacy.pref"))
            continue;
        if (!QFile::copy(f.absoluteFilePath(), outDir + QLatin1Char('/') + f.fileName()))
            return false;
    }
    return true;
}

QString greetdWithAutologin(const QString &config, const QString &user, bool on)
{
    static const QRegularExpression loginName(QStringLiteral("\\A[a-z_][a-z0-9_-]{0,31}\\z"));
    if (on && !loginName.match(user).hasMatch())
        return QString();
    QStringList kept;
    bool inInitial = false;
    for (const QString &line : config.split(QLatin1Char('\n'))) {
        const QString t = line.trimmed();
        if (t.startsWith(QLatin1Char('[')))
            inInitial = t == QLatin1String("[initial_session]");
        if (!inInitial)
            kept << line;
    }
    while (!kept.isEmpty() && kept.last().trimmed().isEmpty())
        kept.removeLast();
    QString out = kept.join(QLatin1Char('\n'));
    if (!out.isEmpty())
        out += QLatin1Char('\n');
    if (on)
        out += QStringLiteral("\n[initial_session]\ncommand = \"/usr/bin/roninos-session\"\nuser = \"%1\"\n").arg(user);
    return out;
}

QString copyFailureMessage(int error)
{
    if (error == ENOSPC || error == EDQUOT)
        return QStringLiteral("There isn't enough free space to install this app.");
    return QStringLiteral("RoninHub couldn't read this file.");
}

bool nvidiaModulesBuilt(const QString &modulesDir)
{
    // "7.10.2+deb13-amd64": by its version numbers first, then by the rest
    auto newer = [](const QString &a, const QString &b) {
        const int c = QVersionNumber::compare(QVersionNumber::fromString(a), QVersionNumber::fromString(b));
        return c != 0 ? c > 0 : a > b;
    };
    QString newest;
    for (const QString &k : QDir(modulesDir).entryList(QDir::Dirs | QDir::NoDotAndDotDot))
        if (QFileInfo::exists(modulesDir + QLatin1Char('/') + k + QStringLiteral("/build")) && (newest.isEmpty() || newer(k, newest)))
            newest = k;
    if (newest.isEmpty())
        return false;
    const QDir dkms(modulesDir + QLatin1Char('/') + newest + QStringLiteral("/updates/dkms"));
    for (const char *m : {"nvidia", "nvidia-modeset", "nvidia-drm", "nvidia-uvm"})
        if (dkms.entryList({QLatin1String(m) + QStringLiteral(".ko*")}, QDir::Files).isEmpty())
            return false;
    return true;
}
