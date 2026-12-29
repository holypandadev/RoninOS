#include "service.h"

#include "extrapackages.h"

#include <QTimer>
#include <QSaveFile>
#include <pwd.h>

#include <QCoreApplication>
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusMessage>
#include <QDir>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QRegularExpression>
#include <QScopeGuard>
#include <QSysInfo>
#include <QThread>

#include <algorithm>
#include <memory>
#include <optional>

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <grp.h>
#include <sys/fsuid.h>
#include <sys/syscall.h>
#include <cerrno>
#include <vector>

#include <QDBusPendingCallWatcher>

#include "dpkgstatus.h"
#include "polkitsubject.h"
#include "aptsources.h"
#include "localfile.h"
#include "sources.h"
#include "boundedrun.h"

namespace {

const QString errorPrefix = QStringLiteral("org.roninos.Hub1.Error.");

QString stateDir() { return qEnvironmentVariable("RONINHUB_STATE_DIR", QStringLiteral("/var/lib/roninhub")); }
QString listsDir() { return qEnvironmentVariable("RONINHUB_APT_LISTS", QStringLiteral("/var/lib/apt/lists")); }
// What was taken out of a folder is out of it after a power cut too.
void syncFolder(const QString &path)
{
    const int fd = ::open(QFile::encodeName(path).constData(), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0)
        return;
    ::fsync(fd);
    ::close(fd);
}
// No room where apt writes: its temporary files (main.cpp: /var/tmp) and its lists.
bool diskFull() { return folderFull({QDir::tempPath(), listsDir()}); }
QString statusFile() { return qEnvironmentVariable("RONINHUB_DPKG_STATUS", QStringLiteral("/var/lib/dpkg/status")); }
// Packages installed from downloaded files: one file per package name, listing the apt source
// files the package added (none: it doesn't update through apt).
QString filesDir() { return stateDir() + QStringLiteral("/files"); }
QString sourcesDir() { return qEnvironmentVariable("RONINHUB_SOURCES_DIR", QStringLiteral("/etc/apt/sources.list.d")); }
// Sources left out of the staged batch, "<file>\t<reason>" per line, and the source parts apt uses
// for the batch (every source file but those), as links.
QString skippedFile() { return stateDir() + QStringLiteral("/skipped"); }
QString sourcesOkDir() { return stateDir() + QStringLiteral("/sources-ok.d"); }
// apt-get's "yes" to taking out a package the person keeps at its version (apt-mark hold)
const QStringList removeHeld{QStringLiteral("-y"), QStringLiteral("--allow-change-held-packages")};
const QString conflictReason = QStringLiteral("its updates conflict with the rest of the system");

QStringList sourceFiles()
{
    QStringList out;
    const QDir dir(sourcesDir());
    for (const QString &name : dir.entryList({QStringLiteral("*.list"), QStringLiteral("*.sources")}, QDir::Files | QDir::System, QDir::Name))
        out << dir.filePath(name);
    return out;
}

QList<AptSource> allSources()
{
    QList<AptSource> out;
    QStringList files = sourceFiles();
    files.prepend(QStringLiteral("/etc/apt/sources.list"));
    for (const QString &f : files) {
        QFile file(f);
        if (file.open(QIODevice::ReadOnly))
            out += parseSourceFile(f, QString::fromUtf8(file.read(1 << 20)));
    }
    return out;
}

QHash<QString, QString> readSkipped()
{
    QHash<QString, QString> out;
    QFile f(skippedFile());
    if (f.open(QIODevice::ReadOnly))
        for (const QString &line : QString::fromUtf8(f.readAll()).split(QLatin1Char('\n')))
            if (line.contains(QLatin1Char('\t')))
                out.insert(line.section(QLatin1Char('\t'), 0, 0), line.section(QLatin1Char('\t'), 1));
    return out;
}

void writeSkipped(const QHash<QString, QString> &skipped)
{
    QDir().mkpath(stateDir());
    QFile f(skippedFile());
    if (f.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        QStringList files = skipped.keys();
        files.sort();
        for (const QString &file : files)
            f.write((file + QLatin1Char('\t') + skipped.value(file) + QLatin1Char('\n')).toUtf8());
    }
    // links to every source file apt may use for the batch
    const QString dir = sourcesOkDir();
    QDir(dir).removeRecursively();
    QDir().mkpath(dir);
    for (const QString &file : sourceFiles())
        if (!skipped.contains(file))
            QFile::link(file, dir + QLatin1Char('/') + QFileInfo(file).fileName());
}

// apt options that leave the skipped sources out, if any.
QStringList batchOptions()
{
    if (readSkipped().isEmpty())
        return {};
    return {QStringLiteral("-o"), QStringLiteral("Dir::Etc::SourceParts=") + sourcesOkDir()};
}

// package -> the source files it added, from the records of packages installed from files.
QHash<QString, QStringList> fileRecords()
{
    QHash<QString, QStringList> out;
    const QDir dir(filesDir());
    for (const QString &name : dir.entryList(QDir::Files)) {
        QFile f(dir.filePath(name));
        QStringList files;
        if (f.open(QIODevice::ReadOnly))
            files = QString::fromUtf8(f.readAll()).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
        out.insert(name, files);
    }
    return out;
}

void writeLines(const QString &path, const QStringList &lines)
{
    QDir().mkpath(QFileInfo(path).path());
    QFile record(path);
    if (record.open(QIODevice::WriteOnly | QIODevice::Truncate))
        for (const QString &s : lines)
            record.write((s + QLatin1Char('\n')).toUtf8());
}
void writeRecord(const QString &package, const QStringList &sources) { writeLines(filesDir() + QLatin1Char('/') + package, sources); }

// What came with an add-on installed from an app's page (gamescope) or for a plugin: the packages that weren't there before.
QString addedDir() { return stateDir() + QStringLiteral("/added"); }
QStringList addedWith(const QString &package)
{
    QFile f(addedDir() + QLatin1Char('/') + package);
    return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.read(1 << 12)).split(QLatin1Char('\n'), Qt::SkipEmptyParts) : QStringList{};
}

// The names apt lists under one of its titles ("The following packages have been kept back:").
QStringList namesUnder(QLatin1String title, const QString &simulation)
{
    QStringList out;
    bool in = false;
    for (const QString &line : simulation.split(QLatin1Char('\n'))) {
        if (line.startsWith(title)) {
            in = true;
            continue;
        }
        if (in && line.startsWith(QLatin1Char(' ')))
            out += line.split(QLatin1Char(' '), Qt::SkipEmptyParts);
        else
            in = false;
    }
    return out;
}

QStringList keptBack(const QString &simulation) { return namesUnder(QLatin1String("The following packages have been kept back"), simulation); }
// Kept at their version (apt-mark hold), and changed all the same: apt does that only when it is told to.
QStringList heldChanged(const QString &simulation) { return namesUnder(QLatin1String("The following held packages will be changed"), simulation); }

// The packages kept at their version, other than `mine`, that `remove` would take out too. apt refuses that without
// a name ("generated breaks, this may be caused by held packages"): it is asked again as if none were kept.
QStringList othersHeld(const QString &simulation, int rc, const QStringList &remove, const QStringList &mine)
{
    QStringList out = heldChanged(rc == 0 ? simulation : AptRunner::simulate(QStringList{QStringLiteral("-o"), QStringLiteral("APT::Ignore-Hold=true")} + remove));
    out.removeIf([&mine](const QString &p) { return mine.contains(p); });
    return out;
}
// Which packages kept at their version stop an apt run that can't even be planned; none when it can. apt names
// them only when asked as if none were kept, and only its classic solver does that.
QStringList heldInTheWay(const QStringList &args)
{
    int rc = 0;
    const QStringList held = heldChanged(AptRunner::simulate(args, &rc));
    return rc == 0 || !held.isEmpty() ? held
                                      : heldChanged(AptRunner::simulate(QStringList{QStringLiteral("-o"), QStringLiteral("APT::Ignore-Hold=true"),
                                                                                    QStringLiteral("-o"), QStringLiteral("APT::Solver=internal")} + args));
}
QString wouldRemoveHeld(const QString &shown, const QStringList &held)
{
    return QStringLiteral("Removing %1 would also remove %2, which must stay at the installed version (apt-mark hold), so RoninHub won't.").arg(shown, nameList(held));
}

// "Inst name [old] (new suite [arch])"; a package new to the system has no [old].
QList<UpgradeInfo> installsIn(const QString &simulation)
{
    static const QRegularExpression inst(QStringLiteral("^Inst (\\S+) (?:\\[([^\\]]+)\\] )?\\((\\S+)"));
    QList<UpgradeInfo> out;
    for (const auto &line : simulation.split(QLatin1Char('\n'))) {
        const auto m = inst.match(line);
        if (m.hasMatch())
            out << UpgradeInfo{m.captured(1), m.captured(2), m.captured(3), 0};
    }
    return out;
}

// Download sizes from "'url' name_version_arch.deb size hash".
void addSizes(QList<UpgradeInfo> &list, const QStringList &aptArgs)
{
    QProcess p;
    p.start(qEnvironmentVariable("RONINHUB_APT_GET", QStringLiteral("/usr/bin/apt-get")),
            QStringList{QStringLiteral("-qq"), QStringLiteral("--print-uris")} + aptArgs);
    p.waitForFinished(120000);
    for (const auto &line : QString::fromUtf8(p.readAllStandardOutput()).split(QLatin1Char('\n'))) {
        const QStringList f = line.split(QLatin1Char(' '), Qt::SkipEmptyParts);
        if (f.size() < 3)
            continue;
        // name_version_arch.deb: a package of the second architecture is "name:arch" in the list
        const QString pkg = f.at(1).section(QLatin1Char('_'), 0, 0);
        const QString arch = f.at(1).section(QLatin1Char('_'), -1).section(QLatin1Char('.'), 0, 0);
        const QString qualified = pkg + QLatin1Char(':') + arch;
        bool listedQualified = false;
        for (const auto &u : list)
            listedQualified = listedQualified || u.name == qualified;
        for (auto &u : list)
            if (u.name == (listedQualified ? qualified : pkg))
                u.size = f.at(2).toLongLong();
    }
}

// Only the chosen updates: apt installs them and what they need, never anything new on its own
// (--only-upgrade) and never a removal.
QStringList chosenCommand(const QStringList &packages)
{
    return QStringList{QStringLiteral("install"), QStringLiteral("--only-upgrade")} + packages;
}

// How an update goes in: apt's options, and what apt says it would do.
struct UpdatePlan {
    QStringList options;
    QString simulation;
    int rc = 0;
    bool good() const { return rc == 0 && simulatedRemovals(simulation).isEmpty(); }
};
// As on Debian, a new version brings what it starts to recommend; but apt takes a program away to make room for it, and
// that would hold every update back. Then the update goes in without anything it only recommends. The options are kept
// with the download (staged-options): the list, its size, the download and the restart do the same.
UpdatePlan planFor(const QStringList &command)
{
    UpdatePlan p{batchOptions(), {}, 0};
    p.simulation = AptRunner::simulate(p.options + command, &p.rc);
    if (p.good())
        return p;
    UpdatePlan alone{p.options + QStringList{QStringLiteral("-o"), QStringLiteral("APT::Install-Recommends=false")}, {}, 0};
    alone.simulation = AptRunner::simulate(alone.options + command, &alone.rc);
    // and where something has to go all the same, only that is named
    return alone.rc == 0 ? alone : p;
}

// What `package` stands for (its Provides) that the other packages going with it depend on.
QStringList neededInPlaceOf(const QString &package, const QStringList &going)
{
    const QStringList provides = relationNames(installedFields(statusFile(), package).value(QStringLiteral("Provides")));
    QStringList out;
    if (provides.isEmpty())
        return out;
    for (const QString &p : going) {
        if (p == package)
            continue;
        const auto fields = installedFields(statusFile(), p);
        for (const QString &need : relationNames(fields.value(QStringLiteral("Depends")) + QLatin1Char(',') + fields.value(QStringLiteral("Pre-Depends"))))
            if (need != package && provides.contains(need) && !out.contains(need))
                out << need;
    }
    return out;
}

// Said for the whole batch and for a choice alike: what would go, and that leaving out the update
// that needs it lets the others through.
QString wouldRemoveMessage(const QStringList &removed)
{
    return QStringLiteral("These updates would remove %1, so RoninHub won't install them on their own. "
                          "Leave out the update that needs this and try again.").arg(nameList(removed));
}

// A program that hangs or writes more than cap is a failure, never a success (cap < 0: its output
// isn't read).
QString run(const QString &program, const QStringList &args, int *exitCode = nullptr, qint64 cap = qint64(64) << 20)
{
    return QString::fromUtf8(boundedRun(program, args, 60000, cap, exitCode));
}

// The architectures dpkg installs: the native one and any foreign ones added.
QStringList dpkgArchitectures()
{
    QStringList out{run(QStringLiteral("/usr/bin/dpkg"), {QStringLiteral("--print-architecture")}).trimmed()};
    out += run(QStringLiteral("/usr/bin/dpkg"), {QStringLiteral("--print-foreign-architectures")}).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
    return out;
}

// Copies everything readable from fd into a new root-only file; false if it doesn't fit.
bool copyInto(int fd, const QString &target, int *failure = nullptr)
{
    int dummy = 0;
    int &err = failure ? *failure : dummy;
    err = 0;
    const int out = ::open(QFile::encodeName(target).constData(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (out < 0) {
        err = errno;
        return false;
    }
    char buf[1 << 16];
    qint64 total = 0;
    bool ok = true;
    for (;;) {
        const ssize_t n = ::read(fd, buf, sizeof buf);
        if (n == 0)
            break;
        if (n < 0 || (total += n) > (qint64(2) << 30)) {
            ok = false;
            break;
        }
        for (ssize_t done = 0; done < n;) {
            const ssize_t w = ::write(out, buf + done, size_t(n - done));
            if (w <= 0) {
                err = w < 0 ? errno : ENOSPC;
                ok = false;
                break;
            }
            done += w;
        }
        if (!ok)
            break;
    }
    if (::close(out) != 0) {  // ext4 may only find the disk full here
        if (ok)
            err = errno;
        ok = false;
    }
    return ok;
}

// The RoninOS icons tarball apt downloaded, unpacked where the app's catalogue looks for icons.
void unpackIcons()
{
    QDir lists(listsDir());
    const QStringList catalogues = roninosComponentFiles(listsDir());
    if (catalogues.isEmpty())
        return;
    const QString prefix = QFileInfo(catalogues.first()).fileName().section(QLatin1Char('_'), 0, -2) + QLatin1Char('_');
    const QStringList tars = lists.entryList({prefix + QStringLiteral("icons-64x64.tar*")}, QDir::Files);
    if (tars.isEmpty())
        return;
    const QString target = stateDir() + QStringLiteral("/icons/64x64");
    const QString fresh = target + QStringLiteral(".new");
    QDir(fresh).removeRecursively();
    QDir().mkpath(fresh);
    if (QProcess::execute(QStringLiteral("/usr/bin/tar"), {QStringLiteral("-xf"), lists.filePath(tars.first()), QStringLiteral("-C"), fresh,
                                                           QStringLiteral("--no-same-owner"), QStringLiteral("--no-same-permissions")}) != 0) {
        QDir(fresh).removeRecursively();
        return;
    }
    QDir(target).removeRecursively();
    QDir().rename(fresh, target);
}

} // namespace

// A .deb the helper may install: its own copy of it and apt's arguments. Or why not, and no copy.
struct DebFile {
    QString error, message;   // error: the D-Bus error's name
    QString copy, package;
    QStringList install;
    bool withRecommended = false;
    QStringList withIt = {};      // copies of the packages it needs that only its maker's source has
    QStringList bringsAuto = {};  // the ones of them nobody asked for by name: they go when nothing needs them
    bool ofTheList = false;       // from RoninHub's list of makers
};

namespace {

// How apt would install the checked .deb at `copy`, and what would be lost with it.
struct FileInstall {
    QStringList install, lost;
    QString simulation;
    int rc = 0;
};
FileInstall planInstall(const QString &copy, const QString &fields, bool withRecommended, const QStringList &withIt = {})
{
    FileInstall p;
    p.install = {QStringLiteral("install"), withRecommended ? QStringLiteral("--install-recommends") : QStringLiteral("--no-install-recommends"),
                 QStringLiteral("--"), copy};
    p.install += withIt;
    p.simulation = AptRunner::simulate(p.install, &p.rc);
    // Something goes: allowed only when the file takes its place, as Valve's Steam does with
    // steam-devices (owner, 23 Dec), and never one of RoninOS's own.
    const QStringList removed = p.rc == 0 ? simulatedRemovals(p.simulation) : QStringList{};
    if (removed.isEmpty())
        p.install.insert(1, QStringLiteral("--no-remove"));
    else
        p.lost = lostWith(removed, parseControl(fields),
                          protectedPackages() + removableApps() + importantInstalledPackages(statusFile()) + roninosPackages(statusFile()));
    // a source that went with this app, or that the person took out, comes back with it: dpkg takes a
    // configuration file that is missing for one the person deleted, and the app would get no updates
    p.install = QStringList{QStringLiteral("-o"), QStringLiteral("Dpkg::Options::=--force-confmiss")} + p.install;
    return p;
}

// Copies the .deb open at `fd` and checks the copy: a whole package for this PC, that replaces
// nothing of RoninOS and takes nothing away but what it stands in for. Every check, and apt, see
// only the copy.
DebFile prepareDeb(int fd, quint64 n, const QStringList &withIt = {})
{
    const auto refused = [](const QString &error, const QString &message) { return DebFile{error, message, {}, {}, {}, false}; };
    const QString spool = stateDir() + QStringLiteral("/spool");
    QDir().mkpath(spool);
    ::chmod(QFile::encodeName(spool).constData(), 0700);
    const QString copy = spool + QLatin1Char('/') + helperInstance() + QLatin1Char('-') + QString::number(n) + QStringLiteral(".deb");
    QFile::remove(copy);
    int copyError = 0;
    if (!copyInto(fd, copy, &copyError)) {
        QFile::remove(copy);
        return refused(QStringLiteral("BadFile"), copyFailureMessage(copyError));
    }
    auto drop = qScopeGuard([copy] { QFile::remove(copy); });
    int rc = 0;
    const QString fields = run(QStringLiteral("/usr/bin/dpkg-deb"), {QStringLiteral("--field"), copy}, &rc, 1 << 20);
    const FileVerdict verdict = checkDebFile(rc == 0 ? parseControl(fields) : QHash<QString, QString>{}, dpkgArchitectures(),
                                             protectedPackages(), importantInstalledPackages(statusFile()));
    if (!verdict.ok)
        return refused(verdict.error, verdict.message);
    run(QStringLiteral("/usr/bin/dpkg-deb"), {QStringLiteral("--contents"), copy}, &rc, -1);  // only whether its files read
    if (rc != 0)  // a download cut short: its header still reads, its files don't
        return refused(QStringLiteral("InvalidFile"), QStringLiteral("This file is damaged or incomplete. Download it again."));
    // With what its maker recommends, whatever apt's setting says: without it Steam opened a terminal
    // asking to install libraries (owner, 23 Dec: every app installs by itself). Where that can't be, or
    // would take something away, the app alone.
    FileInstall plan = planInstall(copy, fields, true, withIt);
    const bool withRecommended = plan.rc == 0 && plan.lost.isEmpty();
    if (!withRecommended)
        plan = planInstall(copy, fields, false, withIt);
    const QStringList lost = plan.lost;
    const QString sim = plan.simulation;
    rc = plan.rc;
    if (!lost.isEmpty())
        return refused(QStringLiteral("WouldRemove"), QStringLiteral("Installing this would remove %1, so RoninHub won't.").arg(nameList(lost)));
    // apt says that it can't only when it installs, and the reason given was the connection
    if (const QStringList held = rc == 0 ? heldChanged(sim) : QStringList{}; !held.isEmpty())
        return refused(QStringLiteral("Held"), QStringLiteral("%1 must stay at the installed version (apt-mark hold), so RoninHub won't change it.").arg(nameList(held)));
    if (rc != 0) {
        const QStringList missing = missingFromSimulation(sim);
        if (!missing.isEmpty())
            return refused(QStringLiteral("Unsatisfiable"),
                          QStringLiteral("This app needs software RoninOS doesn't have: %1.").arg(missing.join(QStringLiteral(", "))));
        qWarning("apt simulation failed:\n%s", qPrintable(sim.right(2000)));
        return refused(QStringLiteral("Failed"), QStringLiteral("Couldn't check this package. Try again later."));
    }
    drop.dismiss();
    return DebFile{{}, {}, copy, verdict.package, plan.install, withRecommended, withIt};
}

// Once `package` is installed from a file: the apt sources it brought, those it ships there and
// those its scripts wrote there.
QStringList recordSources(const QString &package, const QStringList &sourcesBefore)
{
    QStringList added = newFiles(sourcesBefore, sourceFiles());
    const QString dir = QDir(sourcesDir()).absolutePath() + QLatin1Char('/');
    for (const QString &f : run(QStringLiteral("/usr/bin/dpkg-query"), {QStringLiteral("-L"), package}).split(QLatin1Char('\n'), Qt::SkipEmptyParts))
        if (f.startsWith(dir) && !added.contains(f) && QFileInfo(f).isFile())
            added << f;
    QStringList sources;
    for (const QString &f : std::as_const(added)) {
        QFile file(f);
        if (isExternalSourceFile(QFileInfo(f).fileName()) && file.open(QIODevice::ReadOnly)
            && !parseSourceFile(f, QString::fromUtf8(file.read(1 << 20))).isEmpty())
            sources << f;
    }
    writeRecord(package, sources);
    return sources;
}

// The sources RoninHub itself leaves, for the apps of its list whose .deb brings none.
QString ownSourcePath(const VendorApp &app) { return sourcesDir() + QStringLiteral("/roninhub-") + app.package + QStringLiteral(".sources"); }
QString otherSourceOf(const VendorApp &app)
{
    for (const AptSource &s : allSources())
        if (s.file != ownSourcePath(app) && sameSourceUrl(s.url, app.url))
            return s.file;
    return {};
}
// The key RoninHub checks a maker's source with: the package's, or the newer one it got from the maker.
// Each app has its own: a maker may change the key of one of its sources and not of another.
QString keyPath(const VendorApp &app) { return stateDir() + QStringLiteral("/keys/") + app.package + QStringLiteral(".gpg"); }
VendorApp withItsKey(VendorApp app)
{
    if (QFileInfo::exists(keyPath(app)))
        app.keyring = keyPath(app);
    return app;
}
QString preferencesPath(const VendorApp &app)
{
    return qEnvironmentVariable("RONINHUB_APT_PREFERENCES", QStringLiteral("/etc/apt/preferences.d")) + QStringLiteral("/roninhub-") + app.package + QStringLiteral(".pref");
}
// Once the app is gone: what limits a maker's source has nothing left to limit when no source is of that maker any
// more (Steam's goes with its package, though steam-libs stays), and the key when no source names it.
void dropLeftoversOf(const VendorApp &app, bool shared)
{
    const QList<AptSource> left = allSources();
    if (shared && std::any_of(left.begin(), left.end(), [&](const AptSource &s) { return sameSourceUrl(s.url, app.url); }))
        return;
    QFile::remove(preferencesPath(app));
    if (std::none_of(left.begin(), left.end(), [&](const AptSource &s) { return QDir::cleanPath(s.keyring) == QDir::cleanPath(keyPath(app)); }))
        QFile::remove(keyPath(app));
}
void writeForApt(const QString &path, const QByteArray &text)
{
    QSaveFile f(path);
    if (!f.open(QIODevice::WriteOnly) || f.write(text) < 0 || !f.commit())
        return qWarning("%s couldn't be written", qPrintable(path));
    QFile::setPermissions(path, QFile::ReadOwner | QFile::WriteOwner | QFile::ReadGroup | QFile::ReadOther);
}
void leaveSourceFor(const VendorApp &app)
{
    writeForApt(preferencesPath(app), vendorPreferences(app).toUtf8());
    if (!otherSourceOf(app).isEmpty()) {
        QFile::remove(ownSourcePath(app));
        return;
    }
    // a copy of its own: a renewed key takes its place
    if (QFile shipped(app.keyring); !QFileInfo::exists(keyPath(app)) && shipped.open(QIODevice::ReadOnly)) {
        QDir().mkpath(QFileInfo(keyPath(app)).path());
        writeForApt(keyPath(app), shipped.readAll());
    }
    writeForApt(ownSourcePath(app), vendorSourceFile(withItsKey(app)).toUtf8());
}
// The sources RoninHub answers for: the app's or its own, never the ones the person had before.
QStringList sourcesInCare(const VendorApp &app)
{
    QStringList out = fileRecords().value(app.package);
    QFile f(sourcesFromBefore(app.package));
    const QStringList theirs = f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()).split(QLatin1Char('\n'), Qt::SkipEmptyParts) : QStringList{};
    out.removeIf([&theirs](const QString &s) { return theirs.contains(s); });
    return out;
}
void keepKey(const VendorApp &app, const QByteArray &key)
{
    QDir().mkpath(QFileInfo(keyPath(app)).path());
    writeForApt(keyPath(app), key);
    // the app may have missed the update that brought it (a PC that was off for months)
    const QStringList care = sourcesInCare(app);
    const QList<AptSource> all = allSources();
    for (const AptSource &s : all) {
        if (!care.contains(s.file) || !sameSourceUrl(s.url, app.url) || s.keyring.isEmpty() || s.keyring == keyPath(app))
            continue;
        // another source is checked with that file too, and may still be signed with the old key: the app's
        // gets RoninHub's file instead. Not when something else reads the same address: two keys for one, and
        // apt refuses every source there is.
        if (std::any_of(all.begin(), all.end(), [&](const AptSource &o) { return QDir::cleanPath(o.keyring) == QDir::cleanPath(s.keyring) && !sameSourceUrl(o.url, app.url); })) {
            QFile f(s.file);
            if (std::none_of(all.begin(), all.end(), [&](const AptSource &o) { return (o.file == s.file) != sameSourceUrl(o.url, app.url); }) && f.open(QIODevice::ReadOnly))
                writeForApt(s.file, f.readAll().replace(s.keyring.toUtf8(), keyPath(app).toUtf8()));
            continue;
        }
        const QString dir = QFileInfo(s.keyring).absolutePath();
        if ((s.keyring.endsWith(QLatin1String(".gpg")) || s.keyring.endsWith(QLatin1String(".asc")))
            && (dir == QLatin1String("/usr/share/keyrings") || dir == QLatin1String("/etc/apt/keyrings") || dir == QLatin1String("/etc/apt/trusted.gpg.d")))
            writeForApt(s.keyring, s.keyring.endsWith(QLatin1String(".asc")) ? armouredKeys(key) : key);
    }
}
// A source an installed app of the list was updated from, and that is gone though nobody took it out in
// RoninHub: VSCodium's scripts delete VS Code's each time they run. The app gets RoninHub's.
void bringBackLostSources()
{
    const auto records = fileRecords();
    const QSet<QString> here = installedByArch(statusFile());
    for (const VendorApp &app : vendorApps()) {
        QStringList now = records.value(app.package);
        const auto lost = now.removeIf([](const QString &f) { return !QFileInfo::exists(f); });
        if (lost == 0 || !here.contains(app.package) || !otherSourceOf(app).isEmpty())
            continue;
        leaveSourceFor(app);
        now.removeAll(ownSourcePath(app));
        writeRecord(app.package, now << ownSourcePath(app));
    }
}
// The app's package, or the person, added the maker's source later: RoninHub's goes. Two with different
// keys for one address, and apt refuses every source there is.
void dropDoubledSources()
{
    for (const VendorApp &app : vendorApps()) {
        const QString own = ownSourcePath(app), other = QFileInfo::exists(own) ? otherSourceOf(app) : QString();
        if (other.isEmpty() || !QFile::remove(own))
            continue;
        const auto records = fileRecords();
        for (auto it = records.cbegin(); it != records.cend(); ++it)
            if (it->contains(own)) {
                QStringList now = *it;
                now.removeAll(own);
                if (!now.contains(other) && QFileInfo(other).absolutePath() == QDir(sourcesDir()).absolutePath())
                    now << other;
                writeRecord(it.key(), now);
            }
    }
}

// The maker's list's entry for a package name, if it is there.
std::optional<VendorApp> vendorAppFor(const QString &package)
{
    for (const VendorApp &v : vendorApps())
        if (v.package == package)
            return v;
    return std::nullopt;
}
// Where a maker's .deb is fetched, apart from the system's apt; there only while it is.
QString vendorDir() { return stateDir() + QStringLiteral("/vendor"); }
// That folder, made from nothing each time: apt takes a file already there for the one it would download.
// Why it couldn't be, or empty.
QString makeVendorDir(const VendorApp &app)
{
    const QString dir = vendorDir();
    QDir(dir).removeRecursively();
    for (const char *sub : {"/lists/partial", "/archives/partial", "/get"})
        QDir().mkpath(dir + QLatin1String(sub));
    // apt downloads as its own user
    if (const struct passwd *user = ::getpwnam("_apt"); user && ::chown(QFile::encodeName(dir + QStringLiteral("/get")).constData(), user->pw_uid, gid_t(-1)) != 0)
        qWarning("the download folder couldn't be given to _apt");
    QFile conf(dir + QStringLiteral("/apt.conf")), source(dir + QStringLiteral("/source.list"));
    if (conf.open(QIODevice::WriteOnly) && conf.write(vendorAptConfig(dir).toUtf8()) >= 0 && conf.flush()
        && source.open(QIODevice::WriteOnly) && source.write(vendorSourceLine(app).toUtf8()) >= 0 && source.flush())
        return {};
    return copyFailureMessage(conf.error() == QFileDevice::ResourceError || source.error() == QFileDevice::ResourceError ? ENOSPC : EIO);
}
// What finishes an app that brought its own source needs; there only while it is.
QString ownSourcesDir() { return stateDir() + QStringLiteral("/own-sources"); }

} // namespace

HubService::HubService(QObject *parent) : QObject(parent)
{
    registerUpgradeInfo();
    registerPolkitSubject();
    qDBusRegisterMetaType<QMap<QString, QString>>();
    // an add-on taken out in a terminal and put back there is the person's own from then on
    const QSet<QString> now = installedByArch(statusFile());
    for (const QString &name : QDir(addedDir()).entryList(QDir::Files))
        if (!now.contains(name))
            QFile::remove(addedDir() + QLatin1Char('/') + name);
    // Started on demand by D-Bus; gone again a minute after the last job.
    m_idle.setObjectName(QStringLiteral("idle"));
    m_idle.setSingleShot(true);
    m_idle.setInterval(60000);
    connect(&m_idle, &QTimer::timeout, this, [this] {
        if (!m_apt.isRunning() && m_current.isEmpty() && !repairing() && m_asking == 0 && !m_diskBusy)
            QCoreApplication::quit();
        else
            m_idle.start();   // still busy: look again in a minute
    });
    m_idle.start();
    dropDoubledSources();   // here too: until it goes, apt does nothing at all
    m_stopCheck.setInterval(500);
    connect(&m_stopCheck, &QTimer::timeout, this, &HubService::checkStop);
    connect(&m_apt, &AptRunner::progress, this, [this](int percent, const QString &phase) {
        if (!m_current.isEmpty()) {
            percent = m_progressFrom + percent * (m_progressTo - m_progressFrom) / 100;
            emit Progress(m_current, percent, phase);
            toOwner(m_jobs.value(m_current), QStringLiteral("Progress"), {m_current, percent, phase});
        }
    });
}

void HubService::touch() { m_idle.start(); }

void HubService::stopWhenIdle(std::function<void()> quit)
{
    m_stop = std::move(quit);
    m_idle.stop();
    checkStop();
    if (m_stop)
        m_stopCheck.start();
}

void HubService::checkStop()
{
    // a password still being typed is not waited for: nothing has started yet. Only installs are
    // waited for: a download (a job of apt-get -d or update alone) is cut off, as the next try
    // downloads again (audit 18 Dec)
    if (!m_stop || repairing() || m_diskBusy)
        return;
    if (m_keyFetch)
        m_keyFetch->kill();   // its job ends with it
    const bool downloading = m_currentDownloadOnly && m_apt.isRunning() && m_apt.mode() == AptMode::DownloadOnly;
    if ((m_apt.isRunning() || !m_current.isEmpty()) && !downloading)
        return;
    if (downloading)
        m_apt.cancel();
    m_stopCheck.stop();
    auto stop = std::move(m_stop);
    m_stop = nullptr;
    stop();
}

// Not in the catalogue. With the disk full RoninOS's own lists can't be checked either, and its apps are missing there.
bool HubService::rejectUnknown(const QString &name)
{
    return diskFull() ? reject(QStringLiteral("NoRoom"), kNoRoom) : reject(QStringLiteral("NotAnApp"), QStringLiteral("%1 isn't a RoninOS app.").arg(name));
}

bool HubService::reject(const QString &error, const QString &message)
{
    if (m_deferred) {
        // answering a call that waited for polkit
        m_deferred->bus.send(m_deferred->call.createErrorReply(errorPrefix + error, message));
        m_deferred->answered = true;
    } else {
        sendErrorReply(errorPrefix + error, message);
    }
    return false;
}

// Runs `next` once polkit allows the caller `action`, and answers the D-Bus call with what it
// returns. The check is asynchronous: a password prompt nobody answers holds only this call,
// never the helper. Without `interactive`, polkit answers at once and never shows a prompt.
QString HubService::authorize(const QString &action, bool interactive, const std::function<QString()> &next)
{
    // shutting down (stopWhenIdle): nothing new starts, or it would push the stop back
    if (m_stop)
        return reject(QStringLiteral("ShuttingDown"), QStringLiteral("The PC is shutting down.")), QString();
    static const QStringList notApt{QStringLiteral("org.roninos.hub.settings"), QStringLiteral("org.roninos.hub.mount"), QStringLiteral("org.roninos.hub.disks")};
    if (repairing() && !notApt.contains(action))
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is finishing an install that was cut off. Try again in a minute.")), QString();
    QVariant now;
    if (allowThen(action, interactive, [next] { return QVariant(next()); }, &now))
        return now.toString();
    return {};
}

// authorize() for any answer: runs `next` once polkit allows the caller `action` and answers the
// call with what it returns. True when it ran at once (root), with its answer in *now.
bool HubService::allowThen(const QString &action, bool interactive, const std::function<QVariant()> &next, QVariant *now)
{
    const QDBusMessage call = message();
    QDBusConnection bus = connection();
    const QString sender = call.service();
    const auto uid = bus.interface()->serviceUid(sender);
    if (m_trustRoot && uid.isValid() && uid.value() == 0) {
        *now = next();
        return true;
    }
    setDelayedReply(true);
    QDBusMessage check = QDBusMessage::createMethodCall(QStringLiteral("org.freedesktop.PolicyKit1"), QStringLiteral("/org/freedesktop/PolicyKit1/Authority"),
                                                        QStringLiteral("org.freedesktop.PolicyKit1.Authority"), QStringLiteral("CheckAuthorization"));
    check << QVariant::fromValue(PolkitSubject{QStringLiteral("system-bus-name"), {{QStringLiteral("name"), sender}}}) << action
          << QVariant::fromValue(QMap<QString, QString>{}) << uint(interactive ? 1 : 0) << QString();
    auto *watcher = new QDBusPendingCallWatcher(bus.asyncCall(check, interactive ? 10 * 60 * 1000 : 25000), this);
    ++m_asking;   // the password can take longer than the idle minute
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, bus, call, next, interactive](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        --m_asking;
        touch();
        bool allowed = false;
        const QDBusMessage reply = w->reply();
        if (reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty()) {
            const QDBusArgument result = reply.arguments().constFirst().value<QDBusArgument>();
            result.beginStructure();
            result >> allowed;
            result.endStructure();
        }
        Deferred d{bus, call, false};
        m_deferred = &d;
        // asked for the password: most often it was cancelled, by someone who is allowed
        const QString no = interactive ? QStringLiteral("This needs an administrator's password, which wasn't given.") : QStringLiteral("You are not allowed to do this.");
        const QVariant answer = allowed ? next() : (reject(QStringLiteral("NotAllowed"), no), QVariant());
        m_deferred = nullptr;
        if (!d.answered)
            d.bus.send(call.createReply(answer));
    });
    return false;
}

void HubService::loadCatalog()
{
    const CatalogDirs dirs = prepareCatalog(qEnvironmentVariable("RONINHUB_CATALOG_CACHE", QStringLiteral("/var/cache/roninhub/catalog")),
                                            listsDir(), stateDir() + QStringLiteral("/icons"), QStringLiteral("/nonexistent"), QString());
    if (!m_catalog.load({}, dirs.roninos))
        qWarning("catalogue: %s", qPrintable(m_catalog.error()));
}

QString HubService::appName(const QString &package) const
{
    for (const auto &a : m_catalog.apps())
        if (auto *d = a.package(AppPackage::Deb); d && d->ref == package)
            return a.name;
    if (const auto vendor = vendorAppFor(package))
        return vendor->name;
    return package;
}

// For as long as it lives, this thread's file permission checks are the caller's: their user, main
// group and other groups. The helper's own come back after.
CallerFiles::CallerFiles(uint uid)
{
    if (uid == 0) {   // root asks as root
        m_ok = true;
        return;
    }
    struct passwd pw {}, *found = nullptr;
    std::vector<char> buf(16384);
    if (uid == uint(-1) || ::getpwuid_r(uid, &pw, buf.data(), buf.size(), &found) != 0 || !found)
        return;
    int n = 64;
    std::vector<gid_t> groups(n);
    if (::getgrouplist(pw.pw_name, pw.pw_gid, groups.data(), &n) < 0) {
        groups.resize(n);
        if (::getgrouplist(pw.pw_name, pw.pw_gid, groups.data(), &n) < 0)
            return;
    }
    groups.resize(n);
    const int own = ::getgroups(0, nullptr);
    m_groups.resize(own > 0 ? own : 0);
    if (own > 0 && ::getgroups(own, m_groups.data()) != own)
        return;
    // the raw call changes this thread only; glibc's setgroups() would change every thread
    if (::syscall(SYS_setgroups, groups.size(), groups.data()) != 0)
        return;
    m_changed = true;
    ::setfsgid(pw.pw_gid);
    ::setfsuid(uid);
    m_ok = uint(::setfsuid(uint(-1))) == uid && uint(::setfsgid(uint(-1))) == pw.pw_gid;
}

CallerFiles::~CallerFiles()
{
    if (!m_changed)
        return;
    ::setfsuid(0);
    ::setfsgid(0);
    ::syscall(SYS_setgroups, m_groups.size(), m_groups.data());
}

uint HubService::callerUid()
{
    const auto uid = connection().interface()->serviceUid(message().service());
    return uid.isValid() ? uid.value() : uint(-1);
}

// The boot repair, run when the helper starts: after a kill or a power cut mid-install, apt
// refuses everything until dpkg is finished. It returns at once when dpkg is clean.
void HubService::startRepair()
{
    if (repairing())
        return;
    // dpkg --audit takes milliseconds; a clean dpkg must not hold up the call that started us
    QProcess audit;
    audit.start(qEnvironmentVariable("RONINHUB_DPKG", QStringLiteral("/usr/bin/dpkg")), {QStringLiteral("--audit")});
    if (!audit.waitForFinished(30000) || audit.readAllStandardOutput().trimmed().isEmpty())
        return;
    delete m_repair;
    m_repair = new QProcess(this);
    m_repair->setProcessChannelMode(QProcess::MergedChannels);
    connect(m_repair, &QProcess::finished, this, [this] {
        const QByteArray out = m_repair->readAll().trimmed();
        if (!out.isEmpty())
            qInfo("repair:\n%s", out.right(4000).constData());
        touch();
    });
    m_repair->start(qEnvironmentVariable("RONINHUB_REPAIR", QStringLiteral("/usr/libexec/roninhub-boot-repair")), {});
}

bool HubService::repairing() const { return m_repair && m_repair->state() != QProcess::NotRunning; }

QString HubService::startJob(const QStringList &args, AptMode mode, const QString &failure, std::function<void()> after,
                             std::function<void()> always, std::function<bool(bool, const QString &)> verdict,
                             std::function<QString(const QString &)> failureFor)
{
    const QString id = beginJob();
    runJob(id, args, mode, [this, id, failure, after, always, verdict, failureFor](bool ok, const QString &output) {
        if (verdict)
            ok = verdict(ok, output);
        if (!ok)
            qWarning("apt failed:\n%s", qPrintable(output.right(2000)));
        if (ok && after)
            after();
        if (always)
            always();
        QString why = !ok && failureFor ? failureFor(output) : QString();
        // a package the list names that its server no longer has: what failed, then to check for updates
        if (!ok && why.isEmpty() && downloadGoneFromServer(output))
            why = failure.section(QStringLiteral(". "), 0, 0) + QStringLiteral(". ") + kPackagesChanged;
        // a full disk is not the connection, and trying again later won't empty it: dpkg needs room to remove too
        if (!ok && why.isEmpty() && noRoomLeft(output, false))
            why = failure.section(QStringLiteral(". "), 0, 0) + QStringLiteral(". ") + kNoRoom;
        finishJob(id, ok, ok ? QString() : (why.isEmpty() ? failure : why));
    });
    return id;
}

QString HubService::beginJob()
{
    const QString id = jobId(helperInstance(), m_next++);
    m_jobs.insert(id, newJob());
    m_current = id;
    m_progressFrom = 0;
    m_progressTo = 100;
    m_canCancel = m_cancelled = false;
    m_idle.stop();
    return id;
}

void HubService::setCancellable(const QString &id, bool can)
{
    if (m_canCancel == can)
        return;
    m_canCancel = can;
    emit Cancellable(id, can);
    toOwner(m_jobs.value(id), QStringLiteral("Cancellable"), {id, can});
}

// Only what `apt-get --download-only`, `download` or an `update` apart is doing: cutting those off leaves dpkg and
// apt as they were. Once an install runs it is refused: dpkg cut off halfway leaves packages half installed.
bool HubService::Cancel(const QString &job)
{
    touch();
    const HelperJob j = m_jobs.value(job);
    if (!m_canCancel || job != m_current || !calledFromDBus() || message().service() != j.owner || connection().name() != j.bus)
        return false;
    m_cancelled = true;   // between two of its runs too: the next one doesn't start
    if (m_keyFetch)
        m_keyFetch->kill();
    m_apt.cancel();
    return true;
}

void HubService::runJob(const QString &id, const QStringList &args, AptMode mode, std::function<void(bool, const QString &)> done, const QString &dir)
{
    m_current = id;
    m_currentDownloadOnly = mode == AptMode::DownloadOnly;
    disconnect(&m_apt, &AptRunner::finished, this, nullptr);
    connect(&m_apt, &AptRunner::finished, this, done);
    m_apt.start(args, mode, dir);
}

void HubService::finishJob(const QString &id, bool ok, const QString &message)
{
    HelperJob &j = m_jobs[id];
    j.finished = true;
    j.ok = ok;
    j.message = message;
    m_current.clear();
    m_currentDownloadOnly = false;
    m_canCancel = m_cancelled = false;
    sendFinished(id);
    touch();
}

// On RoninHub's own list, read now: a file of the package only root writes, and nothing the caller, the
// environment or a plugin's author says. A list that isn't right has nobody on it.
std::optional<ExtraPackage> HubService::extraPackageFor(const QString &name) const
{
    QString problem;
    const std::optional<QList<ExtraPackage>> all = readExtraPackages(m_extraPackagesFile, true, &problem);
    if (!all) {
        qWarning("%s isn't used: %s", qPrintable(m_extraPackagesFile), qPrintable(problem));
        return std::nullopt;
    }
    for (const ExtraPackage &p : *all)
        if (p.package == name)
            return p;
    return std::nullopt;
}

static QString leftOut(const QString &package);
// Whether `names` go in with all they recommend, as on Debian, and nothing goes for it.
static bool takesRecommended(const QStringList &options, const QStringList &names)
{
    int rc = 0;
    const QString sim = AptRunner::simulate(options + QStringList{QStringLiteral("install"), QStringLiteral("--install-recommends"), QStringLiteral("--")} + names, &rc);
    return rc == 0 && simulatedRemovals(sim).isEmpty();
}

QString HubService::installExtra(const ExtraPackage &extra)
{
    return authorize(QStringLiteral("org.roninos.hub.install"), true, [=, this] {
        const QString shown = extra.name.isEmpty() ? extra.package : extra.name;
        if (Busy())
            return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
        // Debian's and RoninOS's lists alone, so neither it nor what it needs comes from a source a .deb added
        const QString lists = stateDir() + QStringLiteral("/trusted-lists");
        const QString unavailable = QStringLiteral("%1 isn't available right now. Check for updates, then try again.").arg(shown);
        if (!linkTrustedLists(listsDir(), lists))
            return reject(QStringLiteral("NotAvailable"), unavailable), QString();
        const QStringList trusted{QStringLiteral("-o"), QStringLiteral("Dir::State::lists=") + lists + QLatin1Char('/'),
                                  QStringLiteral("-o"), QStringLiteral("Dir::Cache::pkgcache="), QStringLiteral("-o"), QStringLiteral("Dir::Cache::srcpkgcache=")};
        int rc = 0;
        const QStringList names = QStringList{extra.package} + extra.also;
        const bool recommended = takesRecommended(trusted, names);
        const QStringList removed = simulatedRemovals(AptRunner::simulate(trusted + QStringList{QStringLiteral("install"),
            recommended ? QStringLiteral("--install-recommends") : QStringLiteral("--no-install-recommends"), QStringLiteral("--")} + names, &rc));
        if (!removed.isEmpty())
            return reject(QStringLiteral("WouldRemove"), QStringLiteral("Installing %1 would remove %2, so RoninHub won't.").arg(shown, nameList(removed))), QString();
        if (rc != 0)
            return reject(QStringLiteral("NotAvailable"), unavailable), QString();
        // what the person had stays theirs: Remove takes only what came now
        QStringList added;
        const QSet<QString> before = installedByArch(statusFile());
        for (const QString &p : names)
            if (!before.contains(p))
                added << p;
        const QString id = beginJob();
        installNamed(id, trusted, names, recommended, shown, [extra, added] {
            if (!added.isEmpty())
                writeLines(addedDir() + QLatin1Char('/') + extra.package, addedWith(extra.package) + added);
        }, recommended ? QString() : leftOut(shown));
        return id;
    });
}

QString HubService::removeExtra(const ExtraPackage &extra)
{
    // a plugin's programs go one after the other: one password for them, kept a few minutes
    return authorize(extra.app.isEmpty() ? QStringLiteral("org.roninos.hub.remove-extra") : QStringLiteral("org.roninos.hub.remove"), true, [=, this] {
        const QString shown = extra.name.isEmpty() ? extra.package : extra.name;
        if (Busy())
            return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
        QStringList mine;
        const QSet<QString> now = installedByArch(statusFile());
        for (const QString &p : addedWith(extra.package))
            if (now.contains(p) && (p == extra.package || extra.also.contains(p)))
                mine << p;
        if (mine.isEmpty())
            return reject(QStringLiteral("NotAnApp"), QStringLiteral("RoninHub didn't install %1, so it stays.").arg(shown)), QString();
        const QStringList remove = QStringList{QStringLiteral("remove"), QStringLiteral("--")} + mine;
        int simRc = 0;
        const QString sim = AptRunner::simulate(remove, &simRc);
        if (const QStringList held = othersHeld(sim, simRc, remove, mine); !held.isEmpty())
            return reject(QStringLiteral("WouldRemove"), wouldRemoveHeld(shown, held)), QString();
        const RemovalVerdict verdict = checkRemoval(sim, protectedPackages(), importantInstalledPackages(statusFile()));
        if (!verdict.allowed)
            return reject(QStringLiteral("WouldRemoveSystem"), verdict.message), QString();
        QStringList others = simulatedRemovals(sim);
        for (const QString &p : std::as_const(mine)) {
            others.removeAll(p);
            others.removeAll(p.section(QLatin1Char(':'), 0, 0));
        }
        if (!others.isEmpty())
            return reject(QStringLiteral("WouldRemove"), QStringLiteral("Removing %1 would also remove %2, so RoninHub won't.").arg(shown, nameList(others))), QString();
        const QStringList yes = heldChanged(sim).isEmpty() ? QStringList{QStringLiteral("-y")} : removeHeld;
        return startJob(yes + remove, AptMode::Remove, QStringLiteral("Couldn't remove %1. Try again later.").arg(shown),
                        [extra] { QFile::remove(addedDir() + QLatin1Char('/') + extra.package); });
    });
}

QString HubService::InstallDeb(const QString &name)
{
    touch();
    if (!validPackageName(name))
        return reject(QStringLiteral("InvalidName"), QStringLiteral("%1 is not a valid package name.").arg(name)), QString();
    loadCatalog();
    if (!m_catalog.roninosDebs().contains(name)) {
        // its maker's own .deb (one with a page of RoninHub's is in the catalogue too): where it comes from is the list's word, never the caller's
        const std::optional<VendorApp> vendor = vendorAppFor(name);
        if (!vendor)
            if (const std::optional<ExtraPackage> extra = extraPackageFor(name)) {
                // what the system has already is not for a caller to touch: coreutils is there for a plugin's sake
                const QSet<QString> here = installedByArch(statusFile());
                const QStringList all = QStringList{extra->package} + extra->also;
                if (std::any_of(all.begin(), all.end(), [&](const QString &p) { return !here.contains(p); }))
                    return installExtra(*extra);
                if (!extra->app.isEmpty())
                    return reject(QStringLiteral("AlreadyInstalled"), QStringLiteral("%1 is already installed.").arg(extra->name)), QString();
            }
        if (!vendor)
            return rejectUnknown(name), QString();
        return authorize(QStringLiteral("org.roninos.hub.install"), true, [=, this] {
            if (Busy())
                return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
            const QString id = beginJob();
            fetchVendorApp(id, *vendor, false);
            return id;
        });
    }
    return authorize(QStringLiteral("org.roninos.hub.install"), true, [=, this] {
    if (Busy())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
    // the version RoninOS's signed lists have, never a newer one another source offers under the
    // same name; that same version elsewhere too: apt could take either (review of lab/roninhub-audit8).
    // Worked out once allowed and not busy, from the lists as they are now.
    const StoreCandidate candidate = roninosCandidate(listsDir(), name);
    if (candidate.version.isEmpty())
        return reject(QStringLiteral("NotAvailable"), QStringLiteral("%1 isn't available from RoninOS right now. Check for updates, then try again.")
                                                          .arg(appName(name))), QString();
    if (!candidate.otherSource.isEmpty())
        return reject(QStringLiteral("OtherSource"), QStringLiteral("Another app source (%1) offers %2 in the same version as RoninOS, so RoninHub "
                                                                    "can't be sure where it would come from. Remove that source to install it here.")
                                                         .arg(candidate.otherSource, appName(name))), QString();
    const QStringList names{name + QLatin1Char('=') + candidate.version};
    const bool recommended = takesRecommended({}, names);
    const QString id = beginJob();
    installNamed(id, {}, names, recommended, appName(name), {}, recommended ? QString() : leftOut(appName(name)));
    return id;
    });
}

// Fetches a maker's .deb from its own signed source, apart from the system's apt: its lists, then
// the package, which apt checks against them. The system's sources stay as they are (the .deb brings
// its own, and a second one with another key would make apt refuse both).
void HubService::fetchVendorApp(const QString &id, const VendorApp &app, bool haveLists)
{
    const QString dir = vendorDir();
    if (!haveLists) {
        if (const QString why = makeVendorDir(withItsKey(app)); !why.isEmpty()) {
            // the call that asked is answered with the job's id first
            QTimer::singleShot(0, this, [this, id, why] { finishJob(id, false, why); });
            return;
        }
    }
    setCancellable(id, true);
    m_progressFrom = haveLists ? 5 : 0;
    m_progressTo = haveLists ? 50 : 5;
    const QStringList args{QStringLiteral("-c"), dir + QStringLiteral("/apt.conf")};
    runJob(id, args + (haveLists ? QStringList{QStringLiteral("download"), app.package} + app.needs : QStringList{QStringLiteral("update")}),
           AptMode::DownloadOnly, [this, id, app, haveLists](bool ok, const QString &output) {
        if (!ok && !m_cancelled) {
            qWarning("apt failed:\n%s", qPrintable(output.right(2000)));
            const bool tempFull = diskFull();
            const auto fail = [this, id, app, output, tempFull] {
                QDir(vendorDir()).removeRecursively();
                finishJob(id, false, m_cancelled ? QString() : m_stop ? QStringLiteral("The PC is shutting down.") : vendorFailure(output, app, tempFull));
            };
            if (haveLists || tempFull || app.keyUrl.isEmpty() || !signatureRefused(output))
                return fail();
            // the maker may sign with another key by now
            QTimer::singleShot(0, this, [=, this] {
                renewKey(id, app, [=, this](bool renewed) {
                    if (!renewed || m_stop || m_cancelled)
                        return fail();
                    fetchVendorApp(id, app, true);
                });
            });
            return;
        }
        // apt's process is still finishing: go on from the event loop
        QTimer::singleShot(0, this, [this, id, app, haveLists] {
            if (m_stop || m_cancelled) {   // nothing has been installed yet
                QDir(vendorDir()).removeRecursively();
                finishJob(id, false, m_cancelled ? QString() : QStringLiteral("The PC is shutting down."));
            } else if (haveLists) {
                setCancellable(id, false);
                installVendorApp(id, app);
            } else {
                fetchVendorApp(id, app, true);
            }
        });
    }, dir + QStringLiteral("/get"));
}

void HubService::renewKey(const QString &id, const VendorApp &app, const std::function<void(bool)> &done)
{
    VendorApp candidate = app;
    candidate.keyring = vendorDir() + QStringLiteral("/key.gpg");
    if (m_stop || m_cancelled || !makeVendorDir(candidate).isEmpty())
        return done(false);
    const QString got = vendorDir() + QStringLiteral("/get/key");
    m_keyFetch = new QProcess(this);
    // apt's own downloader, as apt's own user: https is checked, and never left for http
    connect(m_keyFetch, &QProcess::errorOccurred, this, [this](QProcess::ProcessError e) {
        if (e == QProcess::FailedToStart)
            emit m_keyFetch->finished(-1, QProcess::CrashExit);
    });
    connect(m_keyFetch, &QProcess::finished, this, [=, this](int code, QProcess::ExitStatus status) {
        m_keyFetch->deleteLater();
        m_keyFetch = nullptr;
        QFile f(got);
        const QByteArray key = status == QProcess::NormalExit && code == 0 && f.size() < (1 << 18) && f.open(QIODevice::ReadOnly) ? publicKeys(f.readAll()) : QByteArray();
        QFile::remove(got);
        if (key.isEmpty() || m_stop || m_cancelled) {
            qWarning("%s's key couldn't be fetched", qPrintable(app.vendor));
            return done(false);
        }
        writeForApt(candidate.keyring, key);
        runJob(id, {QStringLiteral("-c"), vendorDir() + QStringLiteral("/apt.conf"), QStringLiteral("update")}, AptMode::DownloadOnly, [=, this](bool ok, const QString &output) {
            if (ok) {
                keepKey(app, key);
                qInfo("%s's source is signed with another key now: RoninHub has it from %s", qPrintable(app.vendor), qPrintable(app.keyUrl));
            } else {
                qWarning("the key %s publishes doesn't sign its source either:\n%s", qPrintable(app.vendor), qPrintable(output.right(2000)));
            }
            // apt's process is still finishing: go on from the event loop
            QTimer::singleShot(0, this, [done, ok] { done(ok); });
        }, vendorDir() + QStringLiteral("/get"));
    });
    QTimer::singleShot(60000, m_keyFetch, &QProcess::kill);
    m_keyFetch->start(qEnvironmentVariable("RONINHUB_APT_HELPER", QStringLiteral("/usr/lib/apt/apt-helper")),
                      {QStringLiteral("-o"), QStringLiteral("Acquire::https::Timeout=20"), QStringLiteral("download-file"), app.keyUrl, got});
}

void HubService::renewKeys(const QString &id, const QList<VendorApp> &apps, bool any, const std::function<void(bool)> &done)
{
    if (apps.isEmpty()) {
        QDir(vendorDir()).removeRecursively();
        return done(any);
    }
    renewKey(id, apps.first(), [=, this](bool renewed) { renewKeys(id, apps.mid(1), any || renewed, done); });
}

// The fetched .deb, checked and installed exactly as a downloaded one.
void HubService::installVendorApp(const QString &id, const VendorApp &app)
{
    const auto drop = qScopeGuard([] { QDir(vendorDir()).removeRecursively(); });
    const QDir got(vendorDir() + QStringLiteral("/get"));
    const QStringList files = got.entryList({QStringLiteral("*.deb")}, QDir::Files | QDir::NoSymLinks);
    // what it needs from there first, then the app with it
    QStringList order;
    for (const QString &need : app.needs)
        order += files.filter(QRegularExpression(QLatin1Char('^') + QRegularExpression::escape(need) + QLatin1Char('_')));
    for (const QString &f : files)
        if (!order.contains(f))
            order << f;
    DebFile file;
    QStringList withIt;
    bool right = files.size() == 1 + app.needs.size();
    for (qsizetype i = 0; right && i < order.size(); ++i) {
        const int fd = ::open(QFile::encodeName(got.filePath(order.at(i))).constData(), O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) {
            right = false;
            break;
        }
        file = prepareDeb(fd, m_next++, i < app.needs.size() ? QStringList{} : withIt);
        ::close(fd);
        right = file.error.isEmpty() && file.package == (i < app.needs.size() ? app.needs.at(i) : app.package);
        if (i < app.needs.size() && !file.copy.isEmpty())
            withIt << file.copy;
    }
    if (!right) {
        for (const QString &copy : QStringList{file.copy} + withIt)
            QFile::remove(copy);
        finishJob(id, false, file.error.isEmpty() ? vendorFailure({}, app) : file.message);
        return;
    }
    file.ofTheList = true;
    const QSet<QString> here = installedByArch(statusFile());
    // The maker's sources there are now, the person put there; but not what the app itself left: a try that failed
    // halfway, or the app taken out in a terminal.
    if (!presentDebs(statusFile()).contains(app.package)) {
        const QStringList care = sourcesInCare(app);
        QStringList theirs;
        for (const AptSource &s : allSources())
            if (sameSourceUrl(s.url, app.url) && s.file != ownSourcePath(app) && !care.contains(s.file))
                theirs << s.file;
        QFile::remove(sourcesFromBefore(app.package));
        if (!theirs.isEmpty())
            writeLines(sourcesFromBefore(app.package), theirs);
    }
    // nor is one apt had brought already asked for by name (the app taken out in a terminal, and put in again)
    const QStringList automatic = app.needs.isEmpty() ? QStringList{} : run(QStringLiteral("/usr/bin/apt-mark"), {QStringLiteral("showauto")}).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
    for (const QString &need : app.needs)
        if (!here.contains(need) || automatic.contains(need))
            file.bringsAuto << need;
    m_progressFrom = 50;
    m_progressTo = 100;
    installPrepared(id, file, QStringLiteral("Couldn't install %1. Check your internet connection and try again.").arg(app.name));
}

// What a finished install says when the app is in without all it recommends.
static QString onlyPartly(const QString &package)
{
    return QStringLiteral("%1 is installed, but some extra software it recommends couldn't be downloaded. If something in it "
                          "doesn't work, remove it and install it again.").arg(package);
}

// The same when what it recommends can't live with what is installed: trying again would change nothing.
static QString leftOut(const QString &package)
{
    return QStringLiteral("%1 is installed, without some extra software it recommends, because that doesn't get along with "
                          "what you already have.").arg(package);
}

// Installs packages of the system's sources and ends the job. What they only recommend, when it can't be
// downloaded, doesn't stop them: once more without it, in the same job. Everything is downloaded first, in a run of
// its own that never starts dpkg, so until then the person can cancel.
void HubService::installNamed(const QString &id, const QStringList &options, const QStringList &names, bool recommended, const QString &shown,
                              const std::function<void()> &after, const QString &note)
{
    setCancellable(id, true);
    m_progressFrom = 0;
    m_progressTo = 50;
    runJob(id, options + QStringList{QStringLiteral("--download-only")} + aptInstallArgs(names, recommended), AptMode::DownloadOnly, [=, this](bool ok, const QString &output) {
        // apt's process is still finishing: go on from the event loop
        QTimer::singleShot(0, this, [=, this] {
            if (m_cancelled || m_stop)
                return finishJob(id, false, m_cancelled ? QString() : QStringLiteral("The PC is shutting down."));
            if (!ok && recommended && downloadFailed(output))
                return installNamed(id, options, names, false, shown, after, onlyPartly(shown));
            if (!ok) {
                qWarning("apt failed:\n%s", qPrintable(output.right(2000)));
                const QString why = downloadGoneFromServer(output) ? kPackagesChanged : noRoomLeft(output, false) ? kNoRoom : QStringLiteral("Check your internet connection and try again.");
                return finishJob(id, false, QStringLiteral("Couldn't install %1. ").arg(shown) + why);
            }
            setCancellable(id, false);
            m_progressTo = 100;
            installDownloaded(id, options, names, recommended, shown, after, note);
        });
    });
}

void HubService::installDownloaded(const QString &id, const QStringList &options, const QStringList &names, bool recommended, const QString &shown,
                                   const std::function<void()> &after, const QString &note)
{
    runJob(id, options + aptInstallArgs(names, recommended), AptMode::Install, [=, this](bool ok, const QString &output) {
        if (!ok && recommended && !m_stop && downloadFailed(output)) {
            // apt's process is still finishing: go on from the event loop
            QTimer::singleShot(0, this, [=, this] { installNamed(id, options, names, false, shown, after, onlyPartly(shown)); });
            return;
        }
        if (!ok)
            qWarning("apt failed:\n%s", qPrintable(output.right(2000)));
        if (ok && after)
            after();
        const QString why = downloadGoneFromServer(output) ? kPackagesChanged : noRoomLeft(output, false) ? kNoRoom : QStringLiteral("Check your internet connection and try again.");
        finishJob(id, ok, !ok ? QStringLiteral("Couldn't install %1. ").arg(shown) + why : note);
    });
}

// Installs a checked .deb, which fills the job's progress from where it is, and ends the job.
void HubService::installPrepared(const QString &id, const DebFile &file, const QString &failure, bool partly)
{
    const QStringList sourcesBefore = sourceFiles();
    const QString dir = ownSourcesDir();
    QDir(dir).removeRecursively();
    QDir().mkpath(dir + QStringLiteral("/sources"));
    const bool kept = QFile::copy(statusFile(), dir + QStringLiteral("/status"));   // what there was before it
    const int end = m_progressTo;
    m_progressTo = m_progressFrom + (end - m_progressFrom) * 4 / 5;
    runJob(id, QStringList{QStringLiteral("-y")} + file.install, AptMode::Install, [=, this](bool ok, const QString &output) {
        const auto app = ok && file.ofTheList ? vendorAppFor(file.package) : std::nullopt;
        if (app)
            leaveSourceFor(*app);
        QStringList sources = ok ? recordSources(file.package, sourcesBefore) : QStringList{};
        // RoninHub's own, there from an earlier install: neither new nor the package's
        if (const auto listed = ok ? vendorAppFor(file.package) : std::nullopt; listed && QFileInfo::exists(ownSourcePath(*listed)) && !sources.contains(ownSourcePath(*listed))) {
            sources << ownSourcePath(*listed);
            writeRecord(file.package, sources);
        }
        // the person already had the maker's source: it is where this app's updates come from
        if (const QString other = app ? otherSourceOf(*app) : QString(); !other.isEmpty() && !sources.contains(other) && sourceFiles().contains(other)) {
            sources << other;
            writeRecord(file.package, sources);
        }
        if (!file.bringsAuto.isEmpty())   // when it failed too: they may be in, for the next try
            run(QStringLiteral("/usr/bin/apt-mark"), QStringList{QStringLiteral("auto"), QStringLiteral("--")} + file.bringsAuto);
        const bool again = !ok && file.withRecommended && downloadFailed(output);
        if (!again)
            for (const QString &copy : file.withIt)
                QFile::remove(copy);
        if (again) {
            // the app is here: what it only recommends, which couldn't be downloaded, doesn't stop it
            m_progressTo = end;
            QTimer::singleShot(0, this, [=, this] {
                int rc = 0;
                const FileInstall alone = m_stop ? FileInstall{} : planInstall(file.copy, run(QStringLiteral("/usr/bin/dpkg-deb"), {QStringLiteral("--field"), file.copy}, &rc, 1 << 20), false, file.withIt);
                if (m_stop || rc != 0 || alone.rc != 0 || !alone.lost.isEmpty()) {
                    for (const QString &copy : QStringList{file.copy} + file.withIt)
                        QFile::remove(copy);
                    QDir(ownSourcesDir()).removeRecursively();
                    return finishJob(id, false, failure);
                }
                DebFile without = file;
                without.install = alone.install;
                without.withRecommended = false;
                installPrepared(id, without, failure, true);
            });
            return;
        }
        if (ok && kept && !sources.isEmpty()) {
            m_progressFrom = m_progressTo;
            m_progressTo = end;
            // apt's process is still finishing: go on from the event loop
            QTimer::singleShot(0, this, [=, this] { completeFromItsSources(id, file.package, file.copy, sources, partly); });
            return;
        }
        if (!ok)
            qWarning("apt failed:\n%s", qPrintable(output.right(2000)));
        QFile::remove(file.copy);
        QDir(ownSourcesDir()).removeRecursively();
        const QString cause = downloadGoneFromServer(output) ? kPackagesChanged : noRoomLeft(output, false) ? kNoRoom : QString();
        const QString gone = cause.isEmpty() ? failure : failure.section(QStringLiteral(". "), 0, 0) + QStringLiteral(". ") + cause;
        finishJob(id, ok, !ok ? gone : partly ? onlyPartly(file.package) : QString());
    });
}

// The app is in, and brought its own apt source. What its maker recommends may be only there (Steam's
// libraries, which it asked for in a terminal): that source is read, and what installing the app now
// would bring comes too, in the same job. Whatever fails here, the app is installed all the same.
void HubService::completeFromItsSources(const QString &id, const QString &package, const QString &copy, const QStringList &sources, bool partly)
{
    const QString dir = ownSourcesDir();
    const auto done = [this, id, copy, dir](const QString &message) {
        QFile::remove(copy);
        QDir(dir).removeRecursively();
        finishJob(id, true, message);
    };
    QFile conf(dir + QStringLiteral("/apt.conf"));
    bool ready = !m_stop && conf.open(QIODevice::WriteOnly) && conf.write(ownSourcesAptConfig(dir).toUtf8()) > 0 && conf.flush();
    for (const QString &f : sources)
        ready = ready && QFile::copy(f, dir + QStringLiteral("/sources/") + QFileInfo(f).fileName());
    if (!ready)
        return done(onlyPartly(package));
    runJob(id, {QStringLiteral("-c"), conf.fileName(), QStringLiteral("-o"), QStringLiteral("Acquire::Retries=3"), QStringLiteral("update")}, AptMode::DownloadOnly, [=, this](bool ok, const QString &output) {
        if (!ok)
            qWarning("the app's own source couldn't be read:\n%s", qPrintable(output.right(2000)));
        QTimer::singleShot(0, this, [=, this] {
            if (!ok || m_stop)
                return done(onlyPartly(package));
            // as if the app weren't there yet: apt looks at recommended packages only as it installs. Without
            // --no-remove: the app may have taken another's place (steam-devices); only reckoned, not done
            int rc = 0;
            const QString sim = AptRunner::simulate({QStringLiteral("-o"), QStringLiteral("Dir::State::status=") + dir + QStringLiteral("/status"),
                                                     QStringLiteral("-o"), QStringLiteral("Dir::Cache::pkgcache="), QStringLiteral("install"),
                                                     QStringLiteral("--install-recommends"), QStringLiteral("--"), copy}, &rc);
            // not what the app's own install just brought: apt would take it for asked for by name
            const QStringList there = run(QStringLiteral("/usr/bin/dpkg-query"),
                                          {QStringLiteral("-W"), QStringLiteral("-f=${db:Status-Abbrev}\\t${Package}=${Version}\\t${Package}:${Architecture}=${Version}\\n")})
                                          .split(QLatin1Char('\n'), Qt::SkipEmptyParts);
            QSet<QString> installed;
            for (const QString &line : there)
                if (const QStringList f = line.split(QLatin1Char('\t')); f.size() == 3 && f.at(0).startsWith(QLatin1String("ii")))
                    installed << (f.at(2).contains(QLatin1String(":all=")) ? f.at(1) : f.at(2));
            QStringList more = rc == 0 ? simulatedVersions(sim, package) : QStringList{};
            more.removeIf([&installed](const QString &p) { return installed.contains(p); });
            // all of it is in `more` already
            const QStringList install = QStringList{QStringLiteral("install"), QStringLiteral("--no-remove"), QStringLiteral("--no-install-recommends"),
                                                    QStringLiteral("--mark-auto"), QStringLiteral("--")} + more;
            if (more.isEmpty())
                return done(rc != 0 ? leftOut(package) : partly ? onlyPartly(package) : QString());
            AptRunner::simulate(install, &rc);
            if (rc != 0)
                return done(leftOut(package));
            // one that was there, brought by something else, and now goes up a version stays automatic too
            const auto name = [](QString p) { return p.section(QLatin1Char('='), 0, 0).remove(QStringLiteral(":amd64")); };
            QStringList automatic;
            const QStringList manual = run(QStringLiteral("/usr/bin/apt-mark"), {QStringLiteral("showmanual")}).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
            for (const QString &p : more)
                if (!manual.contains(name(p)))
                    automatic << name(p);
            runJob(id, QStringList{QStringLiteral("-y")} + install, AptMode::Install, [=](bool ok, const QString &output) {
                if (!ok)
                    qWarning("what the app recommends couldn't be installed:\n%s", qPrintable(output.right(2000)));
                else if (!automatic.isEmpty())
                    run(QStringLiteral("/usr/bin/apt-mark"), QStringList{QStringLiteral("auto"), QStringLiteral("--")} + automatic);
                done(ok ? QString() : onlyPartly(package));
            });
        });
    });
}

// apt's preference files without the 580 pin, made fresh for each driver change.
static QString prefsWithout580Dir()
{
    return stateDir() + QStringLiteral("/preferences-without-580");
}

QString HubService::InstallDriver(const QString &driver)
{
    touch();
    const QList<QStringList> steps = driverSteps(driver, prefsWithout580Dir());
    if (steps.isEmpty())
        return reject(QStringLiteral("UnknownDriver"), QStringLiteral("RoninHub doesn't offer that driver.")), QString();
    // DKMS told to build nothing: the driver would install without its module and never load, so
    // nothing is installed, and RoninHub says why (audit of main 16d13ae)
    if (dkmsAutoinstallDisabled(qEnvironmentVariable("RONINHUB_DKMS_CONF", QStringLiteral("/etc/dkms"))))
        return reject(QStringLiteral("DkmsAutoinstallOff"),
                      QStringLiteral("DKMS is set not to build drivers by itself (/etc/dkms/no-autoinstall), so the NVIDIA driver "
                                     "wouldn't work. Remove that file to install it.")), QString();
    // a kernel driver: always the admin password, never the store's no-password rule
    return authorize(QStringLiteral("org.roninos.hub.driver"), true, [=, this] {
    if (Busy())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
    // A driver kept at its version (apt-mark hold): apt refuses halfway, and the reason given was the connection.
    QStringList kept;
    const QSet<QString> held = heldByArch(statusFile());
    for (const QStringList &step : steps)
        for (const QString &p : step.contains(QLatin1String("purge")) ? step.mid(step.indexOf(QLatin1String("--")) + 1) : QStringList{})
            if (held.contains(p))
                kept << p;
    if (kept.isEmpty() && !held.isEmpty())   // the same branch again, with a newer one there
        kept = heldChanged(AptRunner::simulate(steps.last()));
    if (!kept.isEmpty())
        return reject(QStringLiteral("Held"), QStringLiteral("The NVIDIA driver must stay at the installed version (apt-mark hold on %1), so RoninHub won't change it.").arg(nameList(kept))), QString();
    if (!preferencesWithout580Pin(qEnvironmentVariable("RONINHUB_APT_PREFERENCES", QStringLiteral("/etc/apt/preferences.d")), prefsWithout580Dir()))
        return reject(QStringLiteral("Failed"), QStringLiteral("Couldn't install the NVIDIA driver. Try again later.")), QString();
    const QString id = beginJob();
    // the branch this PC had, put back if the change fails; none: nothing to put back
    const QString had = driver == QLatin1String("nvidia") ? QStringLiteral("roninos-nvidia-legacy") : QStringLiteral("roninos-nvidia");
    m_driverBefore = presentDebs(statusFile());
    m_driverBrings.clear();
    m_driverGone = m_driverNoRoom = false;
    m_driverHeld.clear();
    m_driverJobPackage = driver == QLatin1String("nvidia") ? QStringLiteral("roninos-nvidia") : QStringLiteral("roninos-nvidia-legacy");
    runDriverStep(id, driver, steps, 0, false, installedDebs(statusFile()).contains(had));
    return id;
    });
}

// One apt run per step; the job finishes after the last one, or at the first that fails. The first
// step removes the other branch: if a later one fails, that branch is put back, so a failed change
// never leaves the PC without the driver it had.
void HubService::runDriverStep(const QString &id, const QString &driver, const QList<QStringList> &steps, int step,
                               bool puttingBack, bool canPutBack)
{
    disconnect(&m_apt, &AptRunner::finished, this, nullptr);
    connect(&m_apt, &AptRunner::finished, this, [=, this](bool aptOk, const QString &output) {
        bool ok = aptOk;
        if (!aptOk && downloadGoneFromServer(output))
            m_driverGone = true;
        if (!aptOk && noRoomLeft(output, false))
            m_driverNoRoom = true;
        // another piece of the driver is kept (its X driver, a library): the download can't be planned, and nothing
        // was changed yet. Asked only once it failed, so what goes through is never refused.
        if (!aptOk && !puttingBack && step < driverFirstChangeStep(driver))
            m_driverHeld = heldInTheWay(steps.at(step));
        if (ok && step + 1 < steps.size()) {
            // apt's process is still finishing: start the next run from the event loop.
            QTimer::singleShot(0, this, [=, this] { runDriverStep(id, driver, steps, step + 1, puttingBack, canPutBack); });
            return;
        }
        if (!ok)
            qWarning("apt failed:\n%s", qPrintable(output.right(2000)));
        // apt can finish even when DKMS built no module (audit 2026-12-15): without them, no driver
        // apt stopped on DKMS's failed build: the build failed, whatever else (audit 2026-12-16, sixth)
        const bool built = !(!aptOk && nvidiaBuildFailed(output)) && (!ok || nvidiaModulesBuilt(qEnvironmentVariable("RONINHUB_MODULES", QStringLiteral("/lib/modules")),
                                                     qEnvironmentVariable("RONINHUB_RUNNING_KERNEL", QSysInfo::kernelVersion()),
                                                     qEnvironmentVariable("RONINHUB_BOOT", QStringLiteral("/boot")),
                                                     qEnvironmentVariable("RONINHUB_DKMS_CONF", QStringLiteral("/etc/dkms"))));
        if (!built) {
            qWarning("apt finished, but the NVIDIA driver's kernel modules weren't built");
            ok = false;
        }
        if (!ok && !puttingBack)
            m_driverNotBuilt = !built;   // why the change failed, for the message after a put back
        // failed before the purge (a download, offline): the driver the PC has is untouched. Only what
        // came before goes (580's pin), and nothing is downloaded to "put back" what is still there
        // (audit 20 Dec: offline, that download failed too, RoninHub said it couldn't put the driver back
        // and the pin stayed)
        if (!ok && !puttingBack && built && step > 0 && step < driverFirstChangeStep(driver)) {
            // only what this change put in: a pin the PC had before (580 installed again) stays, or apt
            // takes roninos-nvidia-legacy with it (review 20 Dec)
            QStringList undo = driverUndoEarly(driver);
            if (!undo.isEmpty() && m_driverBefore.contains(undo.last()))
                undo.clear();
            if (!undo.isEmpty()) {
                QTimer::singleShot(0, this, [=, this] {
                    disconnect(&m_apt, &AptRunner::finished, this, nullptr);
                    connect(&m_apt, &AptRunner::finished, this, [=, this](bool undone, const QString &out) {
                        if (!undone)
                            qWarning("apt couldn't take 580's pin out again:\n%s", qPrintable(out.right(2000)));
                        finishDriverJob(id, false, undone ? QStringLiteral("Couldn't install the NVIDIA driver. Check your internet connection and try again.")
                                                          : QStringLiteral("Couldn't install the NVIDIA driver, nor take its setting for the 580 "
                                                                           "branch out again. Check your internet connection and try the change again."));
                    });
                    m_apt.start(undo, AptMode::Remove);
                });
                return;
            }
        }
        if (!ok && !puttingBack && canPutBack && step > 0) {
            const QString old = driver == QLatin1String("nvidia") ? QStringLiteral("nvidia-legacy") : QStringLiteral("nvidia");
            QTimer::singleShot(0, this, [=, this] { runDriverStep(id, old, driverSteps(old, prefsWithout580Dir()), 0, true, false); });
            return;
        }
        // a first driver (nothing to put back): what this change installed comes out again, so the
        // PC is as before and the driver can be tried again (audit 2026-12-15, fifth)
        if (!ok && !puttingBack && !canPutBack) {
            // also what dpkg left half done: a DKMS package whose build failed stays half configured
            // only what apt said this change's runs bring: never someone's `sudo apt install` made
            // between two runs, nor a package RoninOS needs (independent audit of main 2026-12-16)
            const QSet<QString> keep = protectedPackages() + importantInstalledPackages(statusFile());
            QStringList added;
            for (const QString &p : presentDebs(statusFile()))
                if (!m_driverBefore.contains(p) && m_driverBrings.contains(p) && !keep.contains(p) && !p.startsWith(QLatin1String("linux-image-")))
                    added << p;
            if (!added.isEmpty()) {
                added.sort();
                QTimer::singleShot(0, this, [=, this] { takeOutDriver(id, added, built); });
                return;
            }
        }
        QString message;
        if (!puttingBack)
            message = ok       ? QString()
                        : built ? QStringLiteral("Couldn't install the NVIDIA driver. Check your internet connection and try again.")
                                : QStringLiteral("The NVIDIA driver couldn't be built for this system's kernel. Try again after the next update.");
        else if (ok)
            message = m_driverNotBuilt ? QStringLiteral("The NVIDIA driver couldn't be built for this system's kernel, so the one you had was put back.")
                                       : QStringLiteral("Couldn't install the NVIDIA driver, so the one you had was put back. "
                                                        "Check your internet connection and try again.");
        else
            message = QStringLiteral("Couldn't install the NVIDIA driver, nor put back the one you had. "
                                     "To get it back, restart and choose the version from before this change in the boot menu.");
        finishDriverJob(id, ok && !puttingBack, message);
    });
    // what this run will bring, as apt plans it now ("Inst name [old] (new suite [arch])")
    if (!puttingBack && steps.at(step).contains(QLatin1String("install"))) {
        static const QRegularExpression inst(QStringLiteral("^Inst (\\S+)"), QRegularExpression::MultilineOption);
        for (auto it = inst.globalMatch(AptRunner::simulate(steps.at(step))); it.hasNext();)
            m_driverBrings.insert(it.next().captured(1).section(QLatin1Char(':'), 0, 0));
    }
    m_apt.start(steps.at(step), AptMode::Install);
}

// A first driver that failed: one purge of what the change installed. `built`: apt went through,
// and only DKMS's build failed.
void HubService::takeOutDriver(const QString &id, const QStringList &packages, bool built)
{
    disconnect(&m_apt, &AptRunner::finished, this, nullptr);
    connect(&m_apt, &AptRunner::finished, this, [=, this](bool ok, const QString &output) {
        if (!ok)
            qWarning("apt couldn't take the NVIDIA driver out again:\n%s", qPrintable(output.right(2000)));
        QString message;
        if (ok)
            message = built ? QStringLiteral("Couldn't install the NVIDIA driver, so what it had installed was taken out again. "
                                             "Check your internet connection and try again.")
                            : QStringLiteral("The NVIDIA driver couldn't be built for this system's kernel, so it was taken out again. "
                                             "Try again after the next update.");
        else
            message = built ? QStringLiteral("Couldn't install the NVIDIA driver, and RoninHub couldn't take out what it had installed. "
                                             "Try installing it again.")
                            : QStringLiteral("The NVIDIA driver couldn't be built for this system's kernel, and RoninHub couldn't take it out "
                                             "again. Try installing it again after the next update.");
        finishDriverJob(id, false, message);
    });
    // as RemoveDeb: the purge, simulated, takes out exactly these and nothing RoninOS needs
    static const QRegularExpression remv(QStringLiteral("^(?:Remv|Purg) (\\S+)"), QRegularExpression::MultilineOption);
    const QString plan = AptRunner::simulate(QStringList{QStringLiteral("purge"), QStringLiteral("--")} + packages);
    bool exact = checkRemoval(plan, protectedPackages(), importantInstalledPackages(statusFile())).allowed;
    for (auto it = remv.globalMatch(plan); exact && it.hasNext();)
        exact = packages.contains(it.next().captured(1).section(QLatin1Char(':'), 0, 0));
    if (!exact) {
        qWarning("taking the NVIDIA driver out would remove more than it brought:\n%s", qPrintable(plan.right(2000)));
        disconnect(&m_apt, &AptRunner::finished, this, nullptr);
        QTimer::singleShot(0, this, [this, id, built] {
            finishDriverJob(id, false, built ? QStringLiteral("Couldn't install the NVIDIA driver, and RoninHub couldn't take out what it had installed. "
                                                              "Try installing it again.")
                                             : QStringLiteral("The NVIDIA driver couldn't be built for this system's kernel, and RoninHub couldn't take it out "
                                                              "again. Try installing it again after the next update."));
        });
        return;
    }
    m_apt.start(QStringList{QStringLiteral("-y"), QStringLiteral("purge"), QStringLiteral("--")} + packages, AptMode::Remove);
}

void HubService::finishDriverJob(const QString &id, bool ok, const QString &message)
{
    // the driver is the system's, so its failed mark is too: every user's RoninHub reads it
    // (second audit of main 2026-12-16)
    markDriverFailed(std::exchange(m_driverJobPackage, {}), !ok);
    QString said = message;
    // a download its server no longer had: the packages changed, not the connection (21 Dec)
    static const QRegularExpression network(QStringLiteral("Check your internet connection and try (?:the change )?again\\."));
    const bool gone = std::exchange(m_driverGone, false), noRoom = std::exchange(m_driverNoRoom, false);
    const QStringList held = std::exchange(m_driverHeld, {});
    if (!ok && !held.isEmpty())
        said.replace(network, QStringLiteral("%1 must stay at the installed version (apt-mark hold), so RoninHub won't change it.").arg(nameList(held)));
    else if (!ok && (gone || noRoom))
        said.replace(network, gone ? kPackagesChanged : kNoRoom);
    finishJob(id, ok, said);
}

// stateDir()/driver-failed: one driver package per line, readable by everyone; gone when empty.
void HubService::markDriverFailed(const QString &package, bool failed)
{
    if (package.isEmpty())
        return;
    const QString file = stateDir() + QStringLiteral("/driver-failed");
    QSet<QString> marks;
    QFile in(file);
    if (in.open(QIODevice::ReadOnly))
        for (const QString &line : QString::fromUtf8(in.readAll()).split(QLatin1Char('\n'), Qt::SkipEmptyParts))
            marks.insert(line.trimmed());
    in.close();
    if (failed)
        marks.insert(package);
    else
        marks.remove(package);
    if (marks.isEmpty()) {
        QFile::remove(file);
        return;
    }
    QStringList lines(marks.begin(), marks.end());
    lines.sort();
    QDir().mkpath(stateDir());
    QSaveFile out(file);
    if (out.open(QIODevice::WriteOnly)) {
        out.write((lines.join(QLatin1Char('\n')) + QLatin1Char('\n')).toUtf8());
        out.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ReadGroup | QFileDevice::ReadOther);
        out.commit();
    }
}

QString HubService::RemoveDeb(const QString &name)
{
    touch();
    if (!validPackageName(name))
        return reject(QStringLiteral("InvalidName"), QStringLiteral("%1 is not a valid package name.").arg(name)), QString();
    loadCatalog();
    const bool fromFile = QFileInfo::exists(filesDir() + QLatin1Char('/') + name);
    if (!m_catalog.debAppPackages().contains(name) && !fromFile)
        if (const std::optional<ExtraPackage> extra = extraPackageFor(name))
            return removeExtra(*extra);
    // a store app, a .deb installed from a file, or an app RoninOS preinstalls (the helper's own list)
    if (!m_catalog.debAppPackages().contains(name) && !fromFile && !removableApps().contains(name) && !vendorAppFor(name))
        return rejectUnknown(name), QString();
    return authorize(QStringLiteral("org.roninos.hub.remove"), true, [=, this] {
    if (Busy())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
    // Only a maker's package of RoninHub's list is purged: another's purge may delete data without a word
    QStringList remove{isVendorPackage(name) ? QStringLiteral("purge") : QStringLiteral("remove"), QStringLiteral("--"), name};
    bool needsStay = false;
    QStringList cameWithIt;
    int simRc = 0;
    QString sim = AptRunner::simulate(remove, &simRc);
    // what came only for it (brave-keyring) goes with it, when nothing else is lost
    if (const auto app = vendorAppFor(name); app && !app->needs.isEmpty()) {
        QStringList came;
        const QStringList automatic = run(QStringLiteral("/usr/bin/apt-mark"), {QStringLiteral("showauto")}).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
        for (const QString &need : app->needs)
            if (automatic.contains(need))
                came << need;
        int rc = 0;
        const QString withThem = AptRunner::simulate(remove + came, &rc);
        QStringList others = simulatedRemovals(withThem);
        const QStringList alone = simulatedRemovals(sim);
        others.removeIf([&](const QString &p) { return came.contains(p) || alone.contains(p); });
        if (!came.isEmpty() && rc == 0 && others.isEmpty()) {
            remove += came;
            cameWithIt = came;
            sim = withThem;
            simRc = 0;
        } else {
            needsStay = !came.isEmpty();
        }
    }
    const QStringList sources = sourcesGoneWith(name, needsStay);   // asked while the package is there
    QStringList gone = sources + keysGoneWith(name, sources);
    const std::optional<VendorApp> maker = vendorAppFor(name);
    if (maker)
        gone << sourcesFromBefore(name);
    const bool shared = makersSourceIsShared(name, needsStay);
    RemovalVerdict verdict = checkRemoval(sim, protectedPackages(), importantInstalledPackages(statusFile()));
    bool putsBack = false;
    if (!verdict.allowed) {
        // It took the place of a package RoninOS needs when it was installed: that one comes back.
        const QStringList back = neededInPlaceOf(name, simulatedRemovals(sim));
        if (!back.isEmpty()) {
            for (const QString &p : back)
                remove << p + QLatin1Char('+');
            int rc = 0;
            sim = AptRunner::simulate(remove, &rc);
            if (rc == 0)
                verdict = checkRemoval(sim, protectedPackages(), importantInstalledPackages(statusFile()));
            putsBack = verdict.allowed;
        }
    }
    // The app itself may be kept at its version, or what came with it: the person asked for it to go. Not another one.
    if (const QStringList others = othersHeld(sim, simRc, remove, QStringList{name} + cameWithIt); !others.isEmpty())
        return reject(QStringLiteral("WouldRemove"), wouldRemoveHeld(appName(name), others)), QString();
    if (!verdict.allowed)
        return reject(QStringLiteral("WouldRemoveSystem"), verdict.message), QString();
    return startJob((heldChanged(sim).isEmpty() ? QStringList{QStringLiteral("-y")} : removeHeld) + remove, AptMode::Remove,
                    (putsBack ? QStringLiteral("Couldn't remove %1. Check your internet connection and try again.")
                              : QStringLiteral("Couldn't remove %1. Try again later.")).arg(appName(name)), [name, gone, maker, shared] {
        QFile::remove(filesDir() + QLatin1Char('/') + name);
        for (const QString &f : gone)
            QFile::remove(f);
        if (maker)
            dropLeftoversOf(*maker, shared);
    });
    });
}

QString HubService::InstallFile(const QString &path)
{
    touch();
    // Look at the path without following it, open it once, and from then on use only that descriptor.
    // Both with the caller's own file permissions: a path the caller can't reach gets the same answer
    // as one that doesn't exist, so the helper never tells what is behind a folder they can't open.
    const QByteArray p = QFile::encodeName(path);
    struct stat before {};
    int fd = -1, openError = 0;
    bool found = false;
    {
        const CallerFiles asCaller(callerUid());
        found = asCaller.ok() && !path.isEmpty() && ::lstat(p.constData(), &before) == 0;
        if (found && S_ISREG(before.st_mode)) {
            fd = ::open(p.constData(), O_RDONLY | O_NOFOLLOW | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
            openError = errno;
        }
    }
    if (!found)
        return reject(QStringLiteral("NotFound"), QStringLiteral("RoninHub can't find this file.")), QString();
    if (!S_ISREG(before.st_mode))
        return reject(QStringLiteral("NotAFile"), QStringLiteral("This isn't a file RoninHub can install.")), QString();
    if (fd < 0 && openError == EACCES)
        return reject(QStringLiteral("BadFile"), QStringLiteral("You can't read this file.")), QString();
    if (fd < 0)
        return reject(QStringLiteral("NotAFile"), QStringLiteral("This isn't a file RoninHub can install.")), QString();
    const std::shared_ptr<void> closer(nullptr, [fd](void *) { ::close(fd); });
    struct stat st {};
    if (::fstat(fd, &st) != 0 || st.st_dev != before.st_dev || st.st_ino != before.st_ino)
        return reject(QStringLiteral("NotAFile"), QStringLiteral("This isn't a file RoninHub can install.")), QString();
    const QString problem = checkCallerFile({S_ISREG(st.st_mode), uint(st.st_mode & 07777), uint(st.st_uid), qint64(st.st_size)}, callerUid());
    if (!problem.isEmpty())
        return reject(QStringLiteral("BadFile"), problem), QString();
    if (Busy())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
    return authorize(QStringLiteral("org.roninos.hub.install-file"), true, [=, this] {
        (void)closer;  // the file stays open until polkit has answered
    // asked again: another job may have started while the password was asked
    if (Busy())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();

    const DebFile file = prepareDeb(fd, m_next);
    if (!file.error.isEmpty())
        return reject(file.error, file.message), QString();
    const QString id = beginJob();
    installPrepared(id, file, QStringLiteral("Couldn't install %1. Check your internet connection and try again.").arg(file.package));
    return id;
    });
}

QString HubService::Refresh()
{
    touch();
    return authorize(QStringLiteral("org.roninos.hub.refresh"), false, [=, this] {
    if (Busy())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
    dropDoubledSources();
    bringBackLostSources();
    // A source from outside RoninOS that fails (unreachable, bad signature) is left out of the
    // batch and said plainly; it never fails the check for RoninOS's own updates.
    const QString id = beginJob();
    refreshLists(id, true);
    return id;
    });
}

void HubService::refreshLists(const QString &id, bool mayRenew)
{
    runJob(id, {QStringLiteral("update")}, AptMode::DownloadOnly, [this, id, mayRenew](bool ok, const QString &output) {
        const QList<SkippedSource> failed = failedSources(output, allSources());
        // no source's fault: none is noted as left out, and no key is asked for
        if ((!ok || !failed.isEmpty()) && noRoomLeft(output, diskFull())) {
            qWarning("apt failed:\n%s", qPrintable(output.right(2000)));
            return finishJob(id, false, kRefreshNoRoom);
        }
        // an app of the makers' list that is updated from a source the person had before it
        const auto yours = [](const SkippedSource &f) {
            const QSet<QString> here = installedByArch(statusFile());
            const QList<VendorApp> all = vendorApps();
            return f.reason == kBadSignature && std::any_of(all.begin(), all.end(), [&](const VendorApp &v) {
                return here.contains(v.package) && sameSourceUrl(f.url, v.url) && !sourcesInCare(v).contains(f.file);
            });
        };
        const auto conclude = [=, this] {
            bool onlyExternal = !failed.isEmpty();
            QHash<QString, QString> skipped;
            for (const auto &f : failed) {
                if (QFileInfo(f.file).absolutePath() != QDir(sourcesDir()).absolutePath() || !isExternalSourceFile(QFileInfo(f.file).fileName()))
                    onlyExternal = false;
                else
                    skipped.insert(f.file, f.reason + (yours(f) ? QStringLiteral(". You added this source, so RoninHub doesn't change its key. Set it up again from its maker's site") : QString()));
            }
            // trixie's apt ends `update` with exit code 0 when indexes couldn't be fetched (no network):
            // a failure on RoninOS's or Debian's own sources fails the refresh whatever the exit code
            // (second audit of main 2026-12-16)
            if ((ok && failed.isEmpty()) || onlyExternal) {
                writeSkipped(skipped);
                unpackIcons();
                m_upgradesStamp.clear();
                // when the system last checked: what someone who may not refresh reads as their check's time
                QSaveFile stamp(stateDir() + QStringLiteral("/refreshed"));
                if (stamp.open(QIODevice::WriteOnly) && stamp.commit())
                    QFile::setPermissions(stateDir() + QStringLiteral("/refreshed"), QFile::ReadOwner | QFile::WriteOwner | QFile::ReadGroup | QFile::ReadOther);
                return finishJob(id, true, {});
            }
            qWarning("apt failed:\n%s", qPrintable(output.right(2000)));
            // for want of a network (no DNS, no connection, a captive portal): RoninHub tells it apart
            finishJob(id, false, refreshFailedForNetwork(output) ? kRefreshNoNetwork
                                 : downloadGoneFromServer(output) ? QStringLiteral("Couldn't check for updates. ") + kPackagesChanged
                                                                  : QStringLiteral("Couldn't check for updates. Check your internet connection."));
        };
        // a maker that signs with another key by now: its app would stay without updates from here on
        QList<VendorApp> stale;
        const QSet<QString> here = installedByArch(statusFile());
        for (const VendorApp &app : mayRenew ? vendorApps() : QList<VendorApp>{}) {
            const QStringList care = here.contains(app.package) && !app.keyUrl.isEmpty() ? sourcesInCare(app) : QStringList{};
            if (std::any_of(failed.begin(), failed.end(), [&](const SkippedSource &f) { return f.reason == kBadSignature && care.contains(f.file) && sameSourceUrl(f.url, app.url); }))
                stale << app;
        }
        if (stale.isEmpty())
            return conclude();
        // apt's process is still finishing: go on from the event loop
        QTimer::singleShot(0, this, [=, this] {
            renewKeys(id, stale, false, [=, this](bool any) {
                if (any && !m_stop)
                    refreshLists(id, false);
                else
                    conclude();
            });
        });
    });
}

// Only for someone at the computer (polkit's allow_active, no password): another user's
// background program or a remote session learns nothing about what this PC is missing.
QList<UpgradeInfo> HubService::ListUpgrades()
{
    touch();
    QVariant now;
    const auto list = [this]() -> QVariant {
        bool ok = false;
        const QList<UpgradeInfo> out = upgrades(&ok);
        if (!ok)
            return reject(QStringLiteral("CheckFailed"), QStringLiteral("Updates couldn't be checked right now. Try again in a moment.")), QVariant();
        return QVariant::fromValue(out);
    };
    if (allowThen(QStringLiteral("org.roninos.hub.list-updates"), false, list, &now))
        return now.value<QList<UpgradeInfo>>();
    return {};
}

// Same rule as ListUpgrades: someone at the computer, no password.
QList<UpgradeInfo> HubService::PlanUpgrades(const QStringList &packages)
{
    touch();
    // before polkit is asked
    if (const QString problem = chosenUpdatesProblem(packages); !problem.isEmpty())
        return reject(QStringLiteral("InvalidName"), problem), QList<UpgradeInfo>();
    QVariant now;
    const auto answer = [this, packages]() -> QVariant {
        QList<UpgradeInfo> out;
        if (!plan(packages, &out))
            return QVariant();
        return QVariant::fromValue(out);
    };
    if (allowThen(QStringLiteral("org.roninos.hub.list-updates"), false, answer, &now))
        return now.value<QList<UpgradeInfo>>();
    return {};
}

bool HubService::plan(const QStringList &packages, QList<UpgradeInfo> *out, QStringList *options)
{
    if (packages.isEmpty())
        return reject(QStringLiteral("InvalidName"), QStringLiteral("No update was chosen.")), false;
    if (const QString problem = chosenUpdatesProblem(packages); !problem.isEmpty())
        return reject(QStringLiteral("InvalidName"), problem), false;
    // asked without --no-remove, apt shows what would go; what is done has it
    const UpdatePlan found = planFor(chosenCommand(packages));
    if (const QStringList removed = simulatedRemovals(found.simulation); !removed.isEmpty())
        return reject(QStringLiteral("WouldRemove"), wouldRemoveMessage(removed)), false;
    if (found.rc != 0)
        return reject(QStringLiteral("CantSplit"), QStringLiteral("These system updates can't be installed without the others. Choose all system updates, or none.")), false;
    *out = installsIn(found.simulation);
    if (options)
        *options = found.options;
    return true;
}

// The upgrades apt offers now; *ok is false when apt could not answer (lock, broken lists, a hang).
QList<UpgradeInfo> HubService::upgrades(bool *ok)
{
    *ok = true;
    // Answer from cache until apt's lists or dpkg's status change.
    const QString stamp = upgradesStamp(listsDir(), statusFile());
    if (stamp == m_upgradesStamp)
        return m_upgrades;
    const QStringList command{QStringLiteral("full-upgrade")};
    const UpdatePlan found = planFor(command);
    if (found.rc != 0) {   // apt could not answer: keep nothing, so the next question asks again
        m_upgradesStamp.clear();
        *ok = false;
        return {};
    }
    // the packages new to the system that come with the upgrades too, with no version in `from`
    QList<UpgradeInfo> out = installsIn(found.simulation);
    addSizes(out, found.options + command);
    m_upgradesStamp = stamp;
    m_upgrades = out;
    return out;
}

QString HubService::DownloadUpgrades(const QStringList &packages)
{
    touch();
    // before anyone is asked for a password
    if (const QString problem = chosenUpdatesProblem(packages); !problem.isEmpty())
        return reject(QStringLiteral("InvalidName"), problem), QString();
    return authorize(QStringLiteral("org.roninos.hub.update"), true, [=, this] {
    if (Busy())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
    // An update from an outside source that can't go in with the rest stays out of the batch, and
    // so does a source that makes the whole upgrade fail; each is said plainly in Updates.
    QHash<QString, QString> skipped = readSkipped();
    const QHash<QString, QStringList> records = fileRecords();
    const QStringList everything{QStringLiteral("full-upgrade")};
    UpdatePlan whole = planFor(everything);
    bool changed = false;
    // one the person keeps at its version stays behind by itself, with no conflict: the rest of its source goes on
    const QSet<QString> held = heldByArch(statusFile());
    for (const QString &pkg : keptBack(whole.simulation))
        for (const QString &file : held.contains(pkg) ? QStringList{} : records.value(pkg))
            if (!skipped.contains(file)) {
                skipped.insert(file, conflictReason);
                changed = true;
            }
    if (whole.rc != 0) {
        for (const QString &file : sourceFiles()) {
            if (skipped.contains(file) || !isExternalSourceFile(QFileInfo(file).fileName()))
                continue;
            QHash<QString, QString> trial = skipped;
            trial.insert(file, conflictReason);
            writeSkipped(trial);
            if (planFor(everything).rc == 0) {
                skipped = trial;
                changed = true;
                break;
            }
        }
    }
    writeSkipped(skipped);
    if (changed) {
        m_upgradesStamp.clear();
        whole = planFor(everything);
    }
    // The restart installs upgrades only: a batch that would remove a program is never staged.
    // (A choice of updates is checked the same way by plan() below.)
    if (packages.isEmpty()) {
        const QStringList removed = simulatedRemovals(whole.simulation);
        if (!removed.isEmpty())
            return reject(QStringLiteral("WouldRemove"), wouldRemoveMessage(removed)), QString();
    }
    // The whole batch, or only the chosen updates and what apt says they need.
    QList<UpgradeInfo> batch;
    QStringList command, options;
    if (packages.isEmpty()) {
        bool checked = false;
        batch = upgrades(&checked);
        if (!checked)
            return reject(QStringLiteral("CheckFailed"), QStringLiteral("Updates couldn't be checked right now. Try again in a moment.")), QString();
        options = whole.options;
        command = everything;
    } else {
        if (!plan(packages, &batch, &options))
            return QString();
        command = chosenCommand(packages);
        addSizes(batch, options + command);
    }
    const QString mode = packages.isEmpty() ? QStringLiteral("full-upgrade") : QStringLiteral("install");
    // the sources the batch is planned with, copied now (the files the links name), and moved in
    // place once the download is done: a copy that fails (a full disk) would leave the restart
    // without a source, failing at every restart (review of lab/roninhub-audit8), so it stops here
    const QString parts = QStringLiteral("Dir::Etc::SourceParts=") + sourcesOkDir();
    const QString newSources = stateDir() + QStringLiteral("/staged-sources.d.new");
    if (options.contains(parts)) {
        QDir(newSources).removeRecursively();
        bool copied = QDir().mkpath(newSources);
        for (const QFileInfo &f : QDir(sourcesOkDir()).entryInfoList(QDir::Files | QDir::System))
            if (f.exists())   // a link to a source file removed since: that source is gone, nothing to copy
                copied = copied && QFile::copy(f.absoluteFilePath(), newSources + QLatin1Char('/') + f.fileName());
        if (!copied) {
            QDir(newSources).removeRecursively();
            return reject(QStringLiteral("Failed"), QStringLiteral("Couldn't get the update ready. Make some space on the disk, then try again.")), QString();
        }
    }
    // What roninhub-offline-update installs at the restart: the batch, its download size, the
    // apt options, and the package lists as they are now, so a refresh can't change the batch.
    // False when any of it can't be written (the download may have filled the disk).
    const auto stage = [batch, options, mode, parts] {
        const auto write = [](const char *name, const QByteArray &text) {
            QSaveFile f(stateDir() + QLatin1String(name));
            return f.open(QIODevice::WriteOnly) && f.write(text) == text.size() && f.commit();
        };
        QDir().mkpath(stateDir());
        const QString lists = stateDir() + QStringLiteral("/staged-lists");
        QDir(lists).removeRecursively();
        if (QProcess::execute(QStringLiteral("/usr/bin/cp"), {QStringLiteral("-al"), listsDir(), lists}) != 0) {
            QDir(lists).removeRecursively();
            if (QProcess::execute(QStringLiteral("/usr/bin/cp"), {QStringLiteral("-a"), listsDir(), lists}) != 0)
                return false;
        }
        QFile::remove(lists + QStringLiteral("/lock"));
        // and the sources the batch was planned with, kept apart: a refresh before the restart
        // writes sources-ok.d again, without the skip for a conflict (independent audit of main
        // 2026-12-16), so the restart reads its own copy
        QStringList staged = options;
        if (const qsizetype at = staged.indexOf(parts); at >= 0)
            staged[at] = QStringLiteral("Dir::Etc::SourceParts=") + stateDir() + QStringLiteral("/staged-sources.d");   // moved in place before this
        staged += QStringList{QStringLiteral("-o"), QStringLiteral("Dir::State::Lists=") + lists, QStringLiteral("-o"), QStringLiteral("Dir::Cache::pkgcache="),
                              QStringLiteral("-o"), QStringLiteral("Dir::Cache::srcpkgcache=")};
        qint64 size = 0;
        QByteArray packages;
        for (const auto &u : batch) {
            size += u.size;
            packages += (u.name + QLatin1Char(' ') + u.to + QLatin1Char('\n')).toUtf8();
        }
        // How the restart installs it: "full-upgrade", or "install" of exactly the staged packages.
        return write("/staged-options", staged.join(QLatin1Char('\n')).toUtf8() + '\n') && write("/staged-size", QByteArray::number(size) + '\n')
            && write("/staged-command", mode.toUtf8() + '\n') && write("/staged", packages);
    };
    const auto notStaged = std::make_shared<bool>(false);
    return startJob(QStringList{QStringLiteral("-y"), QStringLiteral("-d"), QStringLiteral("--no-remove")} + options + command, AptMode::DownloadOnly,
                    QStringLiteral("Couldn't download the RoninOS update. Check your internet connection."), {}, {},
                    [options, parts, newSources, stage, notStaged](bool ok, const QString &) {
        if (!ok)
            return false;
        // The update staged before is none from here on, until this one is whole: a power cut halfway would leave its
        // list with this one's options, and the restart would install that. Gone from the disk before the rest changes.
        const QString list = stateDir() + QStringLiteral("/staged"), aside = list + QStringLiteral(".old");
        QFile::remove(aside);
        const bool listed = QFileInfo::exists(list);
        if (listed && !QFile::rename(list, aside)) {
            qWarning("couldn't move %s to %s", qPrintable(list), qPrintable(aside));
            return false;
        }
        if (listed)
            syncFolder(stateDir());
        const auto keepEarlier = [&] {
            if (listed)
                QFile::rename(aside, list);
        };
        // the sources copied before the download go in place now, before anything is staged; a
        // move that fails is a failed download, never a staged update without its sources
        if (options.contains(parts)) {
            // and the ones of the update staged before, which stays, go back (review of #52)
            const QString sources = stateDir() + QStringLiteral("/staged-sources.d"), old = sources + QStringLiteral(".old");
            QDir(old).removeRecursively();
            const bool earlier = QFileInfo::exists(sources);
            if (earlier && !QDir().rename(sources, old)) {
                keepEarlier();
                qWarning("couldn't move %s to %s", qPrintable(newSources), qPrintable(sources));
                return false;
            }
            if (!QDir().rename(newSources, sources)) {
                if (earlier)
                    QDir().rename(old, sources);
                keepEarlier();
                qWarning("couldn't move %s to %s", qPrintable(newSources), qPrintable(sources));
                return false;
            }
            QDir(old).removeRecursively();
        }
        const bool whole = stage();
        QFile::remove(aside);
        if (whole)
            return true;
        // half of it is no update to restart for, nor is the one staged before with this one's half
        qWarning("the update couldn't be staged in %s", qPrintable(stateDir()));
        *notStaged = true;
        return false;
    }, [notStaged](const QString &) {
        return *notStaged ? QStringLiteral("Couldn't get the update ready. Make some space on the disk, then try again.") : QString();
    });
    });
}

// What holds off a restart now: "<who>: <why>" for each program blocking shutdown, from logind's
// ListInhibitors, a(ssssuu) of (what, who, why, mode, uid, pid). Not systemd-inhibit --list: its
// columns were cut by position, and a name or reason in Chinese or Japanese shifted them, so the
// block went unseen (audit of lab/roninhub-audit8). A delay, or a block on the power keys, doesn't
// hold a restart; block-weak does, except for a restart root asks for, which this is (real systemd
// 259 lists them so).
// Nothing when logind doesn't say: that isn't "nothing holds it off" (review of #52).
static std::optional<QStringList> shutdownBlockers(const QDBusConnection &bus)
{
    QStringList out;
    const QDBusMessage reply = bus.call(QDBusMessage::createMethodCall(QStringLiteral("org.freedesktop.login1"), QStringLiteral("/org/freedesktop/login1"),
                                                                       QStringLiteral("org.freedesktop.login1.Manager"), QStringLiteral("ListInhibitors")),
                                        QDBus::Block, 5000);
    if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty()) {
        qWarning("couldn't list logind's inhibitors: %s", qPrintable(reply.errorMessage()));
        return std::nullopt;
    }
    const QDBusArgument list = reply.arguments().first().value<QDBusArgument>();
    list.beginArray();
    while (!list.atEnd()) {
        QString what, who, why, mode;
        uint uid = 0, pid = 0;
        list.beginStructure();
        list >> what >> who >> why >> mode >> uid >> pid;
        list.endStructure();
        if ((mode == QLatin1String("block") || mode == QLatin1String("block-weak")) && what.split(QLatin1Char(':')).contains(QLatin1String("shutdown")))
            out << who + QStringLiteral(": ") + why;
    }
    list.endArray();
    return out;
}

// The other people signed in now (not `uid`, nor the login screen), from loginctl's sessions. A
// session left "closing" (someone signed out and left a process running: Debian keeps them, with
// KillUserProcesses=no) is nobody's work any more and doesn't count; list-sessions -j doesn't give
// the state, show-session does (review of lab/roninhub-audit8).
// Nothing when loginctl can't tell.
static std::optional<QStringList> othersSignedIn(uint uid)
{
    QStringList out;
    const QString loginctl = qEnvironmentVariable("RONINHUB_LOGINCTL", QStringLiteral("/usr/bin/loginctl"));
    int rc = 0;
    const QJsonDocument list = QJsonDocument::fromJson(run(loginctl, {QStringLiteral("list-sessions"), QStringLiteral("-j")}, &rc).toUtf8());
    if (rc != 0 || !list.isArray()) {
        qWarning("couldn't list the sessions (loginctl: %d)", rc);
        return std::nullopt;
    }
    const QJsonArray sessions = list.array();
    for (const QJsonValue &v : sessions) {
        const QJsonObject o = v.toObject();
        const QString user = o.value(QLatin1String("user")).toString();
        if (!o.value(QLatin1String("class")).toString().startsWith(QLatin1String("user")) || o.value(QLatin1String("uid")).toInteger(-1) == qint64(uid)
            || user.isEmpty() || out.contains(user))
            continue;
        const QString id = o.value(QLatin1String("session")).toString();
        if (!id.isEmpty()
            && run(loginctl, {QStringLiteral("show-session"), id, QStringLiteral("-p"), QStringLiteral("State"), QStringLiteral("--value")}).trimmed()
                   == QLatin1String("closing"))
            continue;
        out << user;
    }
    return out;
}

QString HubService::RestartToUpdate()
{
    touch();
    if (QFileInfo(stateDir() + QStringLiteral("/staged")).size() == 0)
        return reject(QStringLiteral("NothingStaged"), QStringLiteral("There's no downloaded update to install.")), QString();
    const uint uid = callerUid();   // after polkit, the call being answered is gone
    const QDBusConnection bus = connection();   // the system bus (a private one in the tests)
    return authorize(QStringLiteral("org.roninos.hub.update"), true, [=, this] {
    if (Busy())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
    // the restart goes past systemd's inhibitors and other people's sessions when root asks for it:
    // RoninHub asks them first (independent audit of main 2026-12-16)
    const QString unknown = QStringLiteral("Couldn't check whether it's safe to restart right now. Try again in a moment.");
    const auto blockers = shutdownBlockers(bus);
    if (!blockers)
        return reject(QStringLiteral("Failed"), unknown), QString();
    if (!blockers->isEmpty())
        return reject(QStringLiteral("Inhibited"), QStringLiteral("Something is holding off restarting (%1). Restart to update once it's done.")
                                                       .arg(blockers->join(QStringLiteral("; ")))), QString();
    const auto others = othersSignedIn(uid);
    if (!others)
        return reject(QStringLiteral("Failed"), unknown), QString();
    if (!others->isEmpty())
        return reject(QStringLiteral("OthersSignedIn"), QStringLiteral("%1 %2 still signed in. Restarting would close their work, so ask them to sign out first.")
                                                            .arg(others->join(QStringLiteral(", ")), others->size() == 1 ? QStringLiteral("is") : QStringLiteral("are"))), QString();
    // systemd boots into system-update.target when /system-update exists; the update service
    // removes it before anything else.
    const QString link = qEnvironmentVariable("RONINHUB_SYSTEM_UPDATE", QStringLiteral("/system-update"));
    // Another program's offline update (a firmware update) is never thrown away.
    if (const QString theirs = QFileInfo(QFileInfo(link).symLinkTarget()).canonicalFilePath();
        QFileInfo(link).isSymLink() && !theirs.isEmpty() && theirs != QFileInfo(stateDir()).canonicalFilePath())
        return reject(QStringLiteral("Busy"), QStringLiteral("Another update, such as a firmware update, is waiting for a restart. Restart once, then update.")), QString();
    QFile::remove(link);
    if (!QFile::link(stateDir(), link))
        return reject(QStringLiteral("Failed"), QStringLiteral("Couldn't get the update ready for the restart.")), QString();
    // systemctl returns once the restart is queued; if it can't be, the update is not left
    // waiting to start at some later restart nobody expects.
    int rc = 0;
    run(qEnvironmentVariable("RONINHUB_SYSTEMCTL", QStringLiteral("/usr/bin/systemctl")), {QStringLiteral("reboot")}, &rc);
    if (rc != 0) {
        QFile::remove(link);
        return reject(QStringLiteral("Failed"), QStringLiteral("Couldn't restart the computer. Restart it yourself, then update.")), QString();
    }
    return QString();
    });
}

QString HubService::RemoveSource(const QString &file)
{
    touch();
    const QString refused = QStringLiteral("This isn't an app source RoninHub can remove.");
    // Only an external source file directly in sources.list.d, named exactly, never through a link.
    const QFileInfo fi(file);
    struct stat st {};
    if (!fi.isAbsolute() || QDir::cleanPath(file) != file || fi.absolutePath() != QDir(sourcesDir()).absolutePath()
        || !isExternalSourceFile(fi.fileName()) || ::lstat(QFile::encodeName(file).constData(), &st) != 0 || !S_ISREG(st.st_mode))
        return reject(QStringLiteral("NotASource"), refused), QString();
    return authorize(QStringLiteral("org.roninos.hub.install-file"), true, [=, this] {
    if (Busy())
        return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is busy with another task.")), QString();
    QFile f(file);
    const QList<AptSource> entries = f.open(QIODevice::ReadOnly) ? parseSourceFile(file, QString::fromUtf8(f.read(1 << 20))) : QList<AptSource>{};
    f.close();
    if (!QFile::remove(file))
        return reject(QStringLiteral("Failed"), QStringLiteral("Couldn't remove this app source.")), QString();
    // Its keyring goes too, when it sits where keyrings live and no package owns it.
    for (const auto &e : entries) {
        const QString key = QDir::cleanPath(e.keyring);
        const QString dir = QFileInfo(key).absolutePath();
        int owned = 0;
        if (key.isEmpty() || !(dir == QLatin1String("/etc/apt/keyrings") || dir == QLatin1String("/usr/share/keyrings") || dir == QLatin1String("/etc/apt/trusted.gpg.d")))
            continue;
        run(QStringLiteral("/usr/bin/dpkg-query"), {QStringLiteral("-S"), key}, &owned);
        bool usedElsewhere = false;
        for (const auto &other : allSources())
            usedElsewhere = usedElsewhere || QDir::cleanPath(other.keyring) == key;
        if (owned != 0 && !usedElsewhere)
            QFile::remove(key);
    }
    // Its downloaded lists go too, not at the next refresh: they still said it offers what a RoninOS
    // app is refused for (review of #52). One that another source also uses stays.
    QStringList kept;
    for (const auto &other : allSources())
        kept << aptListPrefix(other.url);
    QDir lists(listsDir());
    for (const auto &e : entries) {
        const QString prefix = aptListPrefix(e.url);
        if (prefix.isEmpty())
            continue;
        for (const QString &name : lists.entryList(QDir::Files))
            if (name.startsWith(prefix) && std::none_of(kept.cbegin(), kept.cend(), [&](const QString &k) {
                    return k.size() >= prefix.size() && name.startsWith(k);
                }))
                lists.remove(name);
    }
    // Packages that brought it no longer update through it.
    const QHash<QString, QStringList> records = fileRecords();
    for (auto it = records.cbegin(); it != records.cend(); ++it)
        if (it.value().contains(file)) {
            QStringList rest = it.value();
            rest.removeAll(file);
            writeRecord(it.key(), rest);
        }
    QHash<QString, QString> skipped = readSkipped();
    skipped.remove(file);
    writeSkipped(skipped);
    m_upgradesStamp.clear();
    const QString id = jobId(helperInstance(), m_next++);
    m_jobs.insert(id, newJob(true, true));
    sendFinished(id);
    return id;
    });
}

bool HubService::JobStatus(const QString &job, bool &ok, QString &message)
{
    touch();
    const auto it = m_jobs.constFind(job);
    if (it == m_jobs.constEnd()) {
        ok = false;
        message = QStringLiteral("No such job.");
        return true;
    }
    ok = it->ok;
    message = it->message;
    return it->finished;
}

QString HubService::SetAutologin(bool on)
{
    touch();
    const uint uid = callerUid();
    const struct passwd *pw = uid == uint(-1) ? nullptr : ::getpwuid(uid);
    const QString user = pw ? QString::fromLocal8Bit(pw->pw_name) : QString();
    if (user.isEmpty())
        return reject(QStringLiteral("NotAllowed"), QStringLiteral("You are not allowed to do this.")), QString();
    return authorize(QStringLiteral("org.roninos.hub.settings"), true, [=, this] {
    const QString path = qEnvironmentVariable("RONINHUB_GREETD_CONFIG", QStringLiteral("/etc/greetd/config.toml"));
    QFile in(path);
    const QString before = in.open(QIODevice::ReadOnly) ? QString::fromUtf8(in.readAll()) : QString();
    in.close();
    const QString after = greetdWithAutologin(before, user, on);
    if (after.isNull())
        return reject(QStringLiteral("Failed"), QStringLiteral("Your user name can't log in on its own.")), QString();
    QSaveFile out(path);
    if (!out.open(QIODevice::WriteOnly) || out.write(after.toUtf8()) < 0 || !out.commit())
        return reject(QStringLiteral("Failed"), QStringLiteral("Couldn't change how you log in.")), QString();
    QFile::setPermissions(path, QFile::ReadOwner | QFile::WriteOwner | QFile::ReadGroup | QFile::ReadOther);
    const QString id = jobId(helperInstance(), m_next++);
    m_jobs.insert(id, newJob(true, true));
    sendFinished(id);
    return id;
    });
}

// Runs `work` on a thread of its own once polkit allows `action`, as a job whose end the caller is told.
QString HubService::diskJob(const QString &action, const std::function<DiskJobs::Result(uid_t, gid_t)> &work)
{
    touch();
    const uint uid = callerUid();
    const struct passwd *pw = uid == uint(-1) ? nullptr : ::getpwuid(uid);
    if (!pw)
        return reject(QStringLiteral("NotAllowed"), QStringLiteral("You are not allowed to do this.")), QString();
    const gid_t gid = pw->pw_gid;
    return authorize(action, true, [=, this] {
        if (m_diskBusy)
            return reject(QStringLiteral("Busy"), QStringLiteral("RoninHub is still working on a disk. Try again in a moment.")), QString();
        m_diskBusy = true;
        const QString id = jobId(helperInstance(), m_next++);
        m_jobs.insert(id, newJob());
        auto result = std::make_shared<DiskJobs::Result>();
        QThread *thread = QThread::create([=] { *result = work(uid, gid); });
        connect(thread, &QThread::finished, this, [=, this] {
            thread->deleteLater();
            m_diskBusy = false;
            HelperJob &job = m_jobs[id];
            job.finished = true;
            job.ok = result->ok;
            job.message = result->message;
            sendFinished(id);
            touch();
        });
        thread->start();
        return id;
    });
}

QString HubService::MountDisk(const QString &uuid)
{
    return diskJob(QStringLiteral("org.roninos.hub.mount"), [uuid](uid_t uid, gid_t gid) { return DiskJobs::mount(uuid, uid, gid); });
}
QString HubService::UnmountDisk(const QString &uuid)
{
    return diskJob(QStringLiteral("org.roninos.hub.mount"), [uuid](uid_t, gid_t) { return DiskJobs::unmount(uuid); });
}
QString HubService::SetDiskAtStart(const QString &uuid, bool on)
{
    return diskJob(QStringLiteral("org.roninos.hub.disks"), [uuid, on](uid_t uid, gid_t gid) { return DiskJobs::setAtStart(uuid, on, uid, gid); });
}
QString HubService::SetAppsDisk(const QString &uuid)
{
    return diskJob(QStringLiteral("org.roninos.hub.disks"), [uuid](uid_t uid, gid_t gid) { return DiskJobs::setAppsDisk(uuid, uid, gid); });
}

bool HubService::Busy()
{
    touch();
    // between a driver change's runs apt is idle, but the job goes on
    return m_apt.isRunning() || !m_current.isEmpty() || repairing();
}

bool HubService::exportOn(QDBusConnection &bus)
{
    return bus.registerObject(QStringLiteral("/org/roninos/Hub1"), this, QDBusConnection::ExportAllSlots);
}

// A job for whoever's call is being answered (after polkit, the call that waited).
HelperJob HubService::newJob(bool finished, bool ok) const
{
    HelperJob j;
    j.finished = finished;
    j.ok = ok;
    if (m_deferred) {
        j.bus = m_deferred->bus.name();
        j.owner = m_deferred->call.service();
    } else if (calledFromDBus()) {
        j.bus = connection().name();
        j.owner = message().service();
    }
    return j;
}

// Progress and Finished went out on the system bus to everyone, and each user's RoninHub kept the
// others' jobs (independent audit of main 2026-12-16): they go to the job's owner only.
void HubService::toOwner(const HelperJob &job, const QString &signal, const QVariantList &args)
{
    if (job.owner.isEmpty())
        return;
    QDBusMessage m = QDBusMessage::createTargetedSignal(job.owner, QStringLiteral("/org/roninos/Hub1"), QStringLiteral("org.roninos.Hub1"), signal);
    m.setArguments(args);
    QDBusConnection(job.bus).send(m);
}

void HubService::sendFinished(const QString &id)
{
    const HelperJob j = m_jobs.value(id);
    emit Finished(id, j.ok, j.message);
    toOwner(j, QStringLiteral("Finished"), {id, j.ok, j.message});
}
