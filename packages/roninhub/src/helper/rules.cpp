#include "rules.h"
#include "vendorapps.h"

#include <cerrno>

#include <QDateTime>
#include <QDir>
#include <QFileInfo>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <QUrl>
#include <QStringList>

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

static QSet<QString> packageList(const char *text)
{
    QSet<QString> out;
    for (const QString &line : QString::fromUtf8(text).split(QLatin1Char('\n'))) {
        const QString name = line.trimmed();
        if (!name.isEmpty() && !name.startsWith(QLatin1Char('#')))
            out.insert(name);
    }
    return out;
}

QSet<QString> protectedPackages() { return packageList(protectedPackagesList()); }

QSet<QString> removableApps() { return packageList(removableAppsList()) - protectedPackages(); }

RemovalVerdict checkRemoval(const QString &simulation, const QSet<QString> &protectedNames, const QSet<QString> &importantPackages)
{
    static const QRegularExpression remv(QStringLiteral("^(?:Remv|Purg) (\\S+)"), QRegularExpression::MultilineOption);
    QStringList removed;
    for (auto it = remv.globalMatch(simulation); it.hasNext();)
        removed << it.next().captured(1).section(QLatin1Char(':'), 0, 0);  // drop any :arch
    if (removed.isEmpty() && simulation.contains(QLatin1String("No space left on device")))   // apt can't even read what is there
        return {false, QStringLiteral("There isn't enough free space to remove this app. Free up some space and try again.")};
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

QStringList aptInstallArgs(const QStringList &names, bool recommended)
{
    return QStringList{QStringLiteral("-y"), QStringLiteral("install"), QStringLiteral("--no-remove"),
                       recommended ? QStringLiteral("--install-recommends") : QStringLiteral("--no-install-recommends"), QStringLiteral("--")} + names;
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
    // Without what they recommend, whatever the system's apt does: this plan is the one tried on real
    // drivers, and one more package could mix the two branches (owner 25 Dec).
    const QString y = QStringLiteral("-y"), alone = QStringLiteral("--no-install-recommends");
    const QStringList remove{y, alone, QStringLiteral("purge"), QStringLiteral("--")};
    if (driver == QLatin1String("nvidia"))
        // 580's closed kernel modules conflict with 620's open ones: they go in the same run. The
        // download plans as apt will once the pin is gone, so without it.
        // the kernel module's package goes in again even when it is in (review 20 Dec): "Install it
        // again" for a driver that didn't start then rebuilds its module, where a plain install of the
        // installed meta package changed nothing
        return {{y, alone, QStringLiteral("-d"), QStringLiteral("-o"), QStringLiteral("Dir::Etc::PreferencesParts=") + prefsWithout580,
                 QStringLiteral("install"), QStringLiteral("--reinstall"), QStringLiteral("--"), QStringLiteral("roninos-nvidia"),
                 QStringLiteral("nvidia-kernel-open-dkms")},
                remove + QStringList{QStringLiteral("roninos-nvidia-legacy"), QStringLiteral("roninos-nvidia-legacy-pin"),
                                     QStringLiteral("nvidia-kernel-dkms")},
                {y, alone, QStringLiteral("install"), QStringLiteral("--no-remove"), QStringLiteral("--reinstall"),
                 QStringLiteral("--"), QStringLiteral("roninos-nvidia"), QStringLiteral("nvidia-kernel-open-dkms")}};
    // apt picks the older branch only once the pin package is installed: pin first; from 620 that
    // is a downgrade.
    if (driver == QLatin1String("nvidia-legacy"))
        // likewise 620's open kernel modules, its power daemon and its tile compiler (nvidia-driver-cuda's),
        // which 580 lacks. With the pin in, removing them makes apt take the 620 packages that stay (the
        // X driver) down to 580, from the download just made.
        return {{y, alone, QStringLiteral("install"), QStringLiteral("--no-remove"), QStringLiteral("--"), QStringLiteral("roninos-nvidia-legacy-pin")},
                {y, alone, QStringLiteral("-d"), QStringLiteral("install"), QStringLiteral("--allow-downgrades"),
                 QStringLiteral("--reinstall"), QStringLiteral("--"), QStringLiteral("roninos-nvidia-legacy"), QStringLiteral("nvidia-kernel-dkms")},
                QStringList{y, alone, QStringLiteral("purge"), QStringLiteral("--allow-downgrades"), QStringLiteral("--"),
                            QStringLiteral("roninos-nvidia"), QStringLiteral("nvidia-kernel-open-dkms"), QStringLiteral("nvidia-powerd"),
                            QStringLiteral("libnvidia-tileiras")},
                {y, alone, QStringLiteral("install"), QStringLiteral("--no-remove"), QStringLiteral("--allow-downgrades"),
                 QStringLiteral("--reinstall"), QStringLiteral("--"), QStringLiteral("roninos-nvidia-legacy"), QStringLiteral("nvidia-kernel-dkms")}};
    return {};
}

int driverFirstChangeStep(const QString &driver)
{
    return driver == QLatin1String("nvidia-legacy") ? 2 : 1;
}

QStringList driverUndoEarly(const QString &driver)
{
    if (driver == QLatin1String("nvidia-legacy"))
        return {QStringLiteral("-y"), QStringLiteral("purge"), QStringLiteral("--"), QStringLiteral("roninos-nvidia-legacy-pin")};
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

bool nvidiaBuildFailed(const QString &aptOutput)
{
    // dpkg configures the DKMS package, and its postinst builds the module: only that step failing is
    // the build. Not its removal (--remove), nor another module's build (review of audit 2026-12-16).
    static const QRegularExpression dkms(QStringLiteral("error processing package nvidia-kernel(-open)?-dkms(:amd64)? \\(--configure\\)"));
    return dkms.match(aptOutput).hasMatch();
}

QString copyFailureMessage(int error)
{
    if (error == ENOSPC || error == EDQUOT)
        return QStringLiteral("There isn't enough free space to install this app.");
    return QStringLiteral("RoninHub couldn't read this file.");
}

namespace {

// dpkg's comparison of two version strings without an epoch (lib/dpkg/version.c verrevcmp): runs of
// non-digits compare character by character, '~' first, letters before other characters; runs of
// digits compare as numbers.
int dpkgOrder(QChar c)
{
    if (c.isDigit())
        return 0;
    if (c.isLetter())
        return c.unicode();
    if (c == QLatin1Char('~'))
        return -1;
    if (!c.isNull())
        return c.unicode() + 256;
    return 0;
}

int dpkgCompare(const QString &a, const QString &b)
{
    qsizetype i = 0, j = 0;
    auto at = [](const QString &s, qsizetype k) { return k < s.size() ? s.at(k) : QChar(); };
    while (i < a.size() || j < b.size()) {
        int firstDiff = 0;
        while ((i < a.size() && !a.at(i).isDigit()) || (j < b.size() && !b.at(j).isDigit())) {
            const int ac = dpkgOrder(at(a, i)), bc = dpkgOrder(at(b, j));
            if (ac != bc)
                return ac - bc;
            ++i;
            ++j;
        }
        while (at(a, i) == QLatin1Char('0'))
            ++i;
        while (at(b, j) == QLatin1Char('0'))
            ++j;
        while (at(a, i).isDigit() && at(b, j).isDigit()) {
            if (!firstDiff)
                firstDiff = a.at(i).unicode() - b.at(j).unicode();
            ++i;
            ++j;
        }
        if (at(a, i).isDigit())
            return 1;
        if (at(b, j).isDigit())
            return -1;
        if (firstDiff)
            return firstDiff;
    }
    return 0;
}

// DKMS's key for a kernel name (dkms_common.postinst _get_newest_kernel_debian): "<version>-<abi>",
// the text before the first '-', then the part after it up to the next '-'.
QString dkmsKernelKey(const QString &kernel)
{
    const qsizetype dash = kernel.indexOf(QLatin1Char('-'));
    const QString version = dash < 0 ? kernel : kernel.left(dash);
    QString abi = dash < 0 ? kernel : kernel.mid(dash + 1);
    abi = abi.left(abi.indexOf(QLatin1Char('-')) < 0 ? abi.size() : abi.indexOf(QLatin1Char('-')));
    return version + QLatin1Char('-') + abi;
}

// DKMS's autoinstall_all_kernels, as its postinst reads it (dkms_common.postinst.in lines 117-122,
// tested at line 191 with [ -z ... ]): /etc/dkms/framework.conf, then framework.conf.d/*.conf in
// order, each sourced as a shell file; the last assignment or unset wins, and any non-empty value
// ("no" too) turns it on.
bool dkmsAutoinstallAllKernels(const QString &confDir)
{
    QStringList files{confDir + QStringLiteral("/framework.conf")};
    const QDir d(confDir + QStringLiteral("/framework.conf.d"));
    for (const QString &f : d.entryList({QStringLiteral("*.conf")}, QDir::Files, QDir::Name))
        files << d.filePath(f);
    static const QRegularExpression assign(QStringLiteral("^\\s*(?:export\\s+)?autoinstall_all_kernels=(\\S*)"));
    static const QRegularExpression unset(QStringLiteral("^\\s*unset\\s+(?:\\S+\\s+)*autoinstall_all_kernels(?:\\s|$)"));
    QString value;
    for (const QString &file : std::as_const(files)) {
        QFile f(file);
        if (!f.open(QIODevice::ReadOnly))
            continue;
        for (const QString &line : QString::fromUtf8(f.readAll()).split(QLatin1Char('\n'))) {
            if (unset.match(line).hasMatch()) {
                value.clear();
                continue;
            }
            const auto m = assign.match(line);
            if (!m.hasMatch())
                continue;
            value = m.captured(1);
            if (value.size() >= 2 && (value.front() == QLatin1Char('"') || value.front() == QLatin1Char('\''))
                && value.back() == value.front())
                value = value.mid(1, value.size() - 2);
        }
    }
    return !value.isEmpty();
}

} // namespace

bool dkmsAutoinstallDisabled(const QString &dkmsConfDir)
{
    return QFileInfo::exists(dkmsConfDir + QStringLiteral("/no-autoinstall"));
}

bool nvidiaModulesBuilt(const QString &modulesDir, const QString &runningKernel, const QString &bootDir, const QString &dkmsConfDir)
{
    // /etc/dkms/no-autoinstall: DKMS's postinst builds nothing (dkms_common.postinst.in lines
    // 113-116), so no kernel is expected to have the modules (second audit of main 2026-12-16)
    if (QFileInfo::exists(dkmsConfDir + QStringLiteral("/no-autoinstall")))
        return true;
    // The kernels DKMS 3.2.2 builds a newly installed module for (dkms_common.postinst), each only
    // if it has headers: with autoinstall_all_kernels set (Debian's default), every kernel; without
    // it, the running kernel and the newest one /boot has a config for, both installed, and when the
    // running kernel isn't installed (a container's), every kernel.
    // Older kernels get their module only from the kernel update that installs them, so a kernel
    // that is neither is not where a failed build shows (audit 2026-12-16, sixth).
    auto installed = [&](const QString &k) { return !k.isEmpty() && QFileInfo::exists(modulesDir + QLatin1Char('/') + k); };
    auto headers = [&](const QString &k) { return QFileInfo::exists(modulesDir + QLatin1Char('/') + k + QStringLiteral("/build/include")); };
    QStringList kernels;
    // Debian turns autoinstall_all_kernels on (dkms 3.1.5 and later, trixie's included): then DKMS
    // builds for every kernel with headers (review of audit 2026-12-16, sixth)
    if (installed(runningKernel) && !dkmsAutoinstallAllKernels(dkmsConfDir)) {
        QString newest;
        QString newestKey = dkmsKernelKey(runningKernel);
        for (const QString &f : QDir(bootDir).entryList({QStringLiteral("config-*")}, QDir::Files)) {
            const QString k = f.mid(7);
            if (dpkgCompare(dkmsKernelKey(k), newestKey) >= 0) {
                newest = k;
                newestKey = dkmsKernelKey(k);
            }
        }
        kernels << runningKernel;
        if (installed(newest) && newest != runningKernel)
            kernels << newest;
    } else {
        kernels = QDir(modulesDir).entryList(QDir::Dirs | QDir::NoDotAndDotDot);
    }
    kernels.removeIf([&](const QString &k) { return !headers(k); });
    if (kernels.isEmpty())
        return false;
    for (const QString &k : std::as_const(kernels)) {
        const QDir dkms(modulesDir + QLatin1Char('/') + k + QStringLiteral("/updates/dkms"));
        for (const char *m : {"nvidia", "nvidia-modeset", "nvidia-drm", "nvidia-uvm"})
            if (dkms.entryList({QLatin1String(m) + QStringLiteral(".ko*")}, QDir::Files).isEmpty())
                return false;
    }
    return true;
}

QString vendorAptConfig(const QString &dir)
{
    // Read after the system's apt.conf.d, so these win. Its hooks after an update don't run: they
    // date the system's own lists. Any index that can't be fetched or checked is a failure (apt
    // alone ends with exit code 0), and nothing unsigned is taken whatever the system allows.
    return QStringLiteral(R"(#clear APT::Update::Pre-Invoke;
#clear APT::Update::Post-Invoke;
#clear APT::Update::Post-Invoke-Success;
APT::Update::Error-Mode "any";
APT::Get::AllowUnauthenticated "false";
Acquire::AllowInsecureRepositories "false";
Acquire::AllowWeakRepositories "false";
Acquire::AllowDowngradeToInsecureRepositories "false";
Acquire::Languages "none";
Dir::Etc::SourceList "%1/source.list";
Dir::Etc::SourceParts "/dev/null";
Dir::Etc::Preferences "/dev/null";
Dir::Etc::PreferencesParts "/dev/null";
Dir::State::Lists "%1/lists";
Dir::Cache::Archives "%1/archives";
Dir::Cache::pkgcache "";
Dir::Cache::srcpkgcache "";
)").arg(dir);
}

QString ownSourcesAptConfig(const QString &dir)
{
    // without the hooks: they would date all of the system's lists as just checked
    return QStringLiteral(R"(#clear APT::Update::Pre-Invoke;
#clear APT::Update::Post-Invoke;
#clear APT::Update::Post-Invoke-Success;
APT::Get::List-Cleanup "false";
Dir::Etc::SourceList "/dev/null";
Dir::Etc::SourceParts "%1/sources";
)").arg(dir);
}

bool downloadFailed(const QString &aptOutput)
{
    static const QRegularExpression failed(QStringLiteral("^E: (Failed to fetch|Unable to fetch some archives)"), QRegularExpression::MultilineOption);
    return failed.match(aptOutput).hasMatch();
}

QStringList simulatedVersions(const QString &simulation, const QString &package)
{
    // Inst name[:arch] [old version] (version origin... [arch]) ...
    static const QRegularExpression inst(QStringLiteral("^Inst ([^\\s:]+)(?::\\S+)? (?:\\[[^\\]]*\\] )?\\((\\S+) .*?\\[([a-z0-9-]+)\\]\\)"),
                                         QRegularExpression::MultilineOption);
    QStringList out;
    for (auto it = inst.globalMatch(simulation); it.hasNext();) {
        const auto m = it.next();
        if (m.captured(1) != package)
            out << m.captured(1) + (m.captured(3) == QLatin1String("all") ? QString() : QLatin1Char(':') + m.captured(3)) + QLatin1Char('=') + m.captured(2);
    }
    return out;
}

QString vendorSourceLine(const VendorApp &app)
{
    return QStringLiteral("deb [arch=amd64 signed-by=%1] %2 %3%4\n")
        .arg(app.keyring, app.url, app.suite, app.component.isEmpty() ? QString() : QLatin1Char(' ') + app.component);
}

QString vendorSourceFile(const VendorApp &app)
{
    return QStringLiteral("# %1's updates, from %2. Added by RoninHub: its package brings no source of its own.\n"
                          "Types: deb\nURIs: %3\nSuites: %4\n%5Architectures: amd64\nSigned-By: %6\n")
        .arg(app.name, app.vendor, app.url, app.suite,
             app.component.isEmpty() ? QString() : QStringLiteral("Components: %1\n").arg(app.component), app.keyring);
}

QString vendorPreferences(const VendorApp &app)
{
    // below the 500 of Debian and the 990 of RoninOS, whatever the version; what only this server has installs and updates as ever
    return QStringLiteral("# %1's server gives only what Debian and RoninOS don't have. Added by RoninHub with %1.\n"
                          "Package: *\nPin: origin \"%2\"\nPin-Priority: 100\n").arg(app.name, QUrl(app.url).host());
}

bool signatureRefused(const QString &output)
{
    static const QRegularExpression refused(QStringLiteral("signature verification failed|GPG error|is not signed"));
    return !output.contains(QLatin1String("does the network require authentication")) && refused.match(output).hasMatch();
}

bool noRoomLeft(const QString &output, bool full)
{
    static const QRegularExpression says(QStringLiteral("No space left on device|enough free space"));
    return says.match(output).hasMatch() || (full && signatureRefused(output));
}

QByteArray publicKeys(const QByteArray &file)
{
    QByteArray out;
    if (!file.contains("-----BEGIN PGP PUBLIC KEY BLOCK-----")) {
        out = file;
    } else {
        QByteArray block;
        enum { Outside, Headers, Data } at = Outside;
        for (const QByteArray &raw : file.split('\n')) {
            const QByteArray line = raw.trimmed();
            if (line == "-----BEGIN PGP PUBLIC KEY BLOCK-----") {
                at = Headers;
                block.clear();
            } else if (at == Headers && line.isEmpty()) {
                at = Data;
            } else if (at == Data && (line.startsWith('=') || line.startsWith("-----END"))) {   // its checksum, or its end
                const auto decoded = QByteArray::fromBase64Encoding(block, QByteArray::AbortOnBase64DecodingErrors);
                if (!decoded)
                    return {};
                out += *decoded;
                at = Outside;
            } else if (at == Data) {
                block += line;
            }
        }
    }
    // an OpenPGP public key packet (tag 6), in the old or the new form
    const uchar first = out.isEmpty() ? 0 : uchar(out.at(0));
    return first == 0xc6 || (first & 0xfc) == 0x98 ? out : QByteArray();
}

QByteArray armouredKeys(const QByteArray &keys)
{
    QByteArray out = "-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n";
    const QByteArray text = keys.toBase64();
    for (qsizetype i = 0; i < text.size(); i += 64)
        out += text.mid(i, 64) + '\n';
    quint32 crc = 0xb704ce;   // its checksum (RFC 4880, 6.1)
    for (const char c : keys) {
        crc ^= quint32(uchar(c)) << 16;
        for (int bit = 0; bit < 8; ++bit)
            crc = (crc << 1) ^ (crc & 0x800000 ? 0x1864cfb : 0);
        crc &= 0xffffff;
    }
    const char sum[] = {char(crc >> 16), char(crc >> 8), char(crc)};
    return out + '=' + QByteArray(sum, 3).toBase64() + "\n-----END PGP PUBLIC KEY BLOCK-----\n";
}

QString vendorFailure(const QString &output, const VendorApp &app, bool tempFull)
{
    const auto says = [&output](const char *pattern) { return QRegularExpression(QLatin1String(pattern)).match(output).hasMatch(); };
    if (noRoomLeft(output, tempFull))
        return QStringLiteral("There isn't enough free space to install %1.").arg(app.name);
    // a captive portal's page isn't signed either: it is the network
    if (!says("does the network require authentication")) {
        if (says("signature verification failed|GPG error|is not signed|Hash Sum mismatch|has unexpected size"))
            return QStringLiteral("Couldn't install %1: what %2's server sent isn't signed by %2, so nothing was installed. Try again later.")
                .arg(app.name, app.vendor);
        // a server that is down can also answer "Network is unreachable" for its IPv6 address
        if (says("Connection refused|timed out") || !says("Could not resolve|Temporary failure resolving|Network is unreachable"))
            return QStringLiteral("Couldn't install %1: %2's server isn't answering. Try again later.").arg(app.name, app.vendor);
    }
    return QStringLiteral("Couldn't install %1. Check your internet connection and try again.").arg(app.name);
}
