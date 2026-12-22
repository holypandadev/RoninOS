#include "diskjobs.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QSaveFile>
#include <QSet>

#include <cerrno>
#include <fcntl.h>
#include <linux/fs.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>

#include "appsdisks.h"
#include "boundedrun.h"
#include "disks.h"

namespace DiskJobs {
namespace {

QString env(const char *name, const char *fallback) { return qEnvironmentVariable(name, QString::fromLatin1(fallback)); }
QString mediaDir() { return env("RONINHUB_MEDIA", "/media"); }

const QString kFstabFailed = QStringLiteral("Couldn't change which disks mount when the PC starts.");

int run(const QString &program, const QStringList &args, int timeoutMs = 90000)
{
    int code = -1;
    const QByteArray out = boundedRun(program, args, timeoutMs, 1 << 20, &code, true);
    if (code != 0)
        qWarning("%s %s: %d %s", qPrintable(program), qPrintable(args.join(QLatin1Char(' '))), code, out.trimmed().constData());
    return code;
}
int systemctl(const QStringList &args) { return run(env("RONINHUB_SYSTEMCTL", "/usr/bin/systemctl"), args); }

Result fail(const QString &message) { return {false, message}; }

// The disk, or why RoninHub leaves it alone.
Result find(const QString &uuid, Disk *out)
{
    bool ok = false;
    const QList<Disk> disks = readDisks(&ok);
    if (!ok)
        return fail(QStringLiteral("Couldn't read this PC's disks. Try again."));
    for (const Disk &d : disks) {
        if (uuid.isEmpty() || d.uuid != uuid)
            continue;
        *out = d;
        if (d.system)
            return fail(QStringLiteral("RoninOS uses this disk, so RoninHub leaves it alone."));
        if (d.managed)
            return fail(QStringLiteral("This disk is set up in /etc/fstab, so RoninHub leaves it alone."));
        if (d.encrypted)
            return fail(QStringLiteral("%1 is encrypted. Unlock it in the Disks app first.").arg(d.name));
        return {true, {}};
    }
    return fail(QStringLiteral("That disk isn't connected."));
}

// fstab as it is; false when it can't be read, so it is never written over with nothing.
bool readFstab(QString *text)
{
    QFile f(fstabPath());
    if (!f.open(QIODevice::ReadOnly))
        return false;
    *text = QString::fromUtf8(f.readAll());
    return text->toUtf8().size() == f.size();   // not UTF-8: writing it back would change it
}

// A new file, then a rename: a power cut leaves the old one or the new one, never half.
bool writeFile(const QString &path, const QString &text)
{
    QSaveFile f(path);
    if (!f.open(QIODevice::WriteOnly) || f.write(text.toUtf8()) < 0)
        return false;
    f.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ReadGroup | QFile::ReadOther);
    return f.commit();
}

bool writeFstab(const QString &text)
{
    if (!writeFile(fstabPath(), text))
        return false;
    systemctl({QStringLiteral("daemon-reload")});
    return true;
}

// An empty mount folder takes no files: without its disk, Flatpak (or anyone) would fill the main
// one instead (seen with Flatpak 1.16.6). Mounting over it still works.
void setImmutable(const QString &dir, bool on)
{
    const int fd = ::open(QFile::encodeName(dir).constData(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0)
        return;
    int flags = 0;
    if (::ioctl(fd, FS_IOC_GETFLAGS, &flags) == 0) {
        flags = on ? flags | FS_IMMUTABLE_FL : flags & ~FS_IMMUTABLE_FL;
        (void)::ioctl(fd, FS_IOC_SETFLAGS, &flags);
    }
    ::close(fd);
}

bool inMedia(const QString &path) { return path.startsWith(mediaDir() + QLatin1Char('/')) && path.count(QLatin1Char('/')) == mediaDir().count(QLatin1Char('/')) + 1; }

// Only an empty folder of ours in /media goes; rmdir never removes one with files.
void dropFolder(const QString &dir)
{
    if (!inMedia(dir) || isMountPoint(dir))
        return;
    setImmutable(dir, false);
    ::rmdir(QFile::encodeName(dir).constData());
}

// Where this disk mounts: where its fstab line says, or a free folder in /media with its name.
QString chooseFolder(const Disk &disk, const QString &fstab)
{
    const QString own = fstabMountPoint(fstab, disk.uuid);
    if (!own.isEmpty())
        return own;
    const QString base = mediaDir() + QLatin1Char('/') + mountFolder(disk);
    for (int i = 1; i < 100; ++i) {
        const QString dir = i == 1 ? base : base + QLatin1Char('-') + QString::number(i);
        const QFileInfo info(dir);
        const bool taken = info.isSymLink() || (info.exists() && !info.isDir()) || isMountPoint(dir)
            || (info.exists() && !QDir(dir).isEmpty(QDir::AllEntries | QDir::Hidden | QDir::System | QDir::NoDotAndDotDot))
            || (QLatin1Char(' ') + fstab.simplified() + QLatin1Char(' ')).contains(QLatin1Char(' ') + dir + QLatin1Char(' '));
        if (!taken)
            return dir;
    }
    return {};
}

bool makeFolder(const QString &dir)
{
    if (!QDir().mkpath(dir))
        return false;
    QFile::setPermissions(dir, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner | QFile::ReadGroup | QFile::ExeGroup | QFile::ReadOther | QFile::ExeOther);
    setImmutable(dir, true);
    return true;
}

// The programs with files open on it, by name.
QStringList programsUsing(const QString &mountPoint)
{
    struct stat fs, above;
    const bool known = ::stat(QFile::encodeName(mountPoint).constData(), &fs) == 0
        && ::stat(QFile::encodeName(QFileInfo(mountPoint).path()).constData(), &above) == 0 && fs.st_dev != above.st_dev;
    QStringList out;
    const QDir proc(QStringLiteral("/proc"));
    for (const QString &pid : proc.entryList(QDir::Dirs | QDir::NoDotAndDotDot)) {
        if (!pid.at(0).isDigit())
            continue;
        const QString base = QStringLiteral("/proc/") + pid;
        QStringList links{base + QStringLiteral("/cwd"), base + QStringLiteral("/root"), base + QStringLiteral("/exe")};
        for (const QString &fd : QDir(base + QStringLiteral("/fd")).entryList(QDir::AllEntries | QDir::System | QDir::NoDotAndDotDot))
            links << base + QStringLiteral("/fd/") + fd;
        for (const QString &link : std::as_const(links)) {
            char target[4096];
            const ssize_t n = ::readlink(QFile::encodeName(link).constData(), target, sizeof target);
            if (n <= 0 || target[0] != '/')
                continue;   // a socket or a pipe
            const QString path = QFile::decodeName(QByteArray(target, n));
            struct stat s;
            // a sandboxed app sees the disk at another path: its device says it is this one
            if (path == mountPoint || path.startsWith(mountPoint + QLatin1Char('/'))
                || (known && ::stat(QFile::encodeName(link).constData(), &s) == 0 && s.st_dev == fs.st_dev)) {
                QFile comm(base + QStringLiteral("/comm"));
                QString name = comm.open(QIODevice::ReadOnly) ? QString::fromUtf8(comm.readAll()).trimmed() : QString();
                // comm stops at 15 letters
                char exe[4096];
                const ssize_t len = name.size() < 15 ? 0 : ::readlink(QFile::encodeName(links.at(2)).constData(), exe, sizeof exe);
                const QString whole = len > 0 ? QFile::decodeName(QByteArray(exe, len)).section(QLatin1Char('/'), -1) : QString();
                if (whole.startsWith(name))
                    name = whole;
                if (!name.isEmpty() && !out.contains(name))
                    out << name;
                break;
            }
        }
    }
    if (out.size() > 1)
        out.removeAll(QStringLiteral("bwrap"));   // the sandbox around an app that is named too
    return out;
}

Result mountAt(const Disk &d, const QString &dir, bool atStart, uid_t uid, gid_t gid)
{
    if (d.fstype == QLatin1String("ntfs")) {
        // ntfs-3g would mount it read-only and say nothing: 14 is hibernated (Fast Startup too), 15
        // is not shut down (ntfs-3g.probe's manual)
        const int state = run(env("RONINHUB_NTFS_PROBE", "/usr/bin/ntfs-3g.probe"), {QStringLiteral("--readwrite"), d.device});
        if (state == 14 || state == 15)
            return fail(QStringLiteral("Windows didn't shut down fully. Start Windows, choose Restart, then try again."));
    }
    if (dir.isEmpty() || !makeFolder(dir))
        return fail(QStringLiteral("Couldn't make a folder to mount %1 in.").arg(d.name));
    // systemd mounts it: a mount made in here would stay in the helper's own view of the files
    const int code = atStart
        ? systemctl({QStringLiteral("start"), dir})
        : run(env("RONINHUB_SYSTEMD_MOUNT", "/usr/bin/systemd-mount"),
              {QStringLiteral("--no-ask-password"), QStringLiteral("--quiet"), QStringLiteral("--collect"), QStringLiteral("--fsck=no"),
               QStringLiteral("--type=") + mountType(d.fstype), QStringLiteral("--options=") + mountOptions(d, uid, gid), d.device, dir});
    if (code == 0 && isMountPoint(dir))
        return {true, {}};
    if (!atStart)
        dropFolder(dir);
    return fail(QStringLiteral("Couldn't mount %1. It may be damaged. The Disks app can check it.").arg(d.name));
}

Result unmountDisk(Disk d)
{
    for (int i = 0; i < 8 && !d.mountPoint.isEmpty(); ++i) {   // once per place it is mounted at
        const QString dir = d.mountPoint;
        // Looked at first: a sandboxed app holds the disk through a mount of its own, so the system
        // unmounts it here without a word while the app still uses it.
        QStringList users = programsUsing(dir);
        const int code = users.isEmpty() ? systemctl({QStringLiteral("stop"), dir}) : -1;
        if (code != 0 || isMountPoint(dir)) {
            if (users.isEmpty())
                users = programsUsing(dir);
            if (users.isEmpty())
                return fail(QStringLiteral("%1 is in use. Close the apps that use it and try again.").arg(d.name));
            return fail(QStringLiteral("%1 is in use by %2. Close it and try again.").arg(d.name, users.mid(0, 3).join(QStringLiteral(", "))));
        }
        if (!d.atStart)
            dropFolder(dir);
        const Result r = find(d.uuid, &d);
        if (!r.ok)
            return {true, {}};   // unplugged meanwhile
    }
    return {true, {}};
}

// One folder on the disk, root's, never through a link someone left there.
bool rootFolder(int parent, const char *name, int *out)
{
    if (::mkdirat(parent, name, 0755) != 0 && errno != EEXIST)
        return false;
    *out = ::openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat s;
    if (*out < 0)
        return false;
    if (::fstat(*out, &s) == 0 && s.st_uid == ::geteuid() && (s.st_mode & (S_IWGRP | S_IWOTH)) == 0)
        return true;
    ::close(*out);
    return false;
}

bool makeAppsFolder(const QString &mountPoint)
{
    const int top = ::open(QFile::encodeName(mountPoint).constData(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (top < 0)
        return false;
    int apps = -1, flatpak = -1;
    const bool ok = rootFolder(top, "RoninOS-apps", &apps) && rootFolder(apps, "flatpak", &flatpak);
    if (flatpak >= 0 && ok)
        ::close(flatpak);
    if (apps >= 0 && ok)
        ::close(apps);
    ::close(top);
    return ok;
}

// Descriptions of disks no app is on and new apps don't go to any more. One that isn't connected
// stays: its apps come back with it.
void forgetEmptyAppsDisks(const QString &chosen)
{
    for (const AppsDisk &a : appsDisks())
        if (a.uuid != chosen && a.ready() && appsIn(a.path).isEmpty())
            QFile::remove(appsDiskFile(a.uuid));
}

} // namespace

Result mount(const QString &uuid, uid_t uid, gid_t gid)
{
    Disk d;
    Result r = find(uuid, &d);
    if (!r.ok || !d.mountPoint.isEmpty())
        return r;
    if (d.missing)
        return fail(QStringLiteral("%1 isn't connected.").arg(d.name));
    QString fstab;
    if (!readFstab(&fstab))
        return fail(QStringLiteral("Couldn't read this PC's disks. Try again."));
    return mountAt(d, chooseFolder(d, fstab), d.atStart, uid, gid);
}

Result unmount(const QString &uuid)
{
    Disk d;
    const Result r = find(uuid, &d);
    return r.ok ? unmountDisk(d) : r;
}

Result setAtStart(const QString &uuid, bool on, uid_t uid, gid_t gid)
{
    Disk d;
    Result r = find(uuid, &d);
    if (!r.ok)
        return r;
    QString fstab;
    if (!readFstab(&fstab))
        return fail(kFstabFailed);
    if (!on) {
        if (!d.atStart)
            return {true, {}};
        if (chosenAppsDisk() == uuid)
            return fail(QStringLiteral("New apps install on %1. Choose another disk in Settings first.").arg(d.name));
        const QString dir = fstabMountPoint(fstab, uuid);
        if (!writeFstab(fstabWithoutDisk(fstab, uuid)))
            return fail(kFstabFailed);
        dropFolder(dir);   // stays while the disk is mounted
        return {true, {}};
    }
    if (d.atStart)
        return {true, {}};
    if (d.unlocked)
        return fail(QStringLiteral("%1 is encrypted, so it can't mount before its password is typed.").arg(d.name));
    if (d.mountPoint.isEmpty()) {
        r = mountAt(d, chooseFolder(d, fstab), false, uid, gid);
        if (!r.ok)
            return r;
        r = find(uuid, &d);
        if (!r.ok)
            return r;
    }
    // mounted by the file manager, elsewhere: it moves to its own folder at the next start
    const QString dir = inMedia(d.mountPoint) ? d.mountPoint : chooseFolder(d, fstab);
    if (dir.isEmpty() || (dir != d.mountPoint && !makeFolder(dir)) || !writeFstab(fstabWithDisk(fstab, d, dir, uid, gid)))
        return fail(kFstabFailed);
    return {true, {}};
}

Result setAppsDisk(const QString &uuid, uid_t uid, gid_t gid)
{
    const QString failed = QStringLiteral("Couldn't change where new apps install.");
    if (uuid.isEmpty()) {
        if (QFile::exists(appsDiskChoiceFile()) && !QFile::remove(appsDiskChoiceFile()))
            return fail(failed);
        forgetEmptyAppsDisks({});
        return {true, {}};
    }
    Disk d;
    Result r = find(uuid, &d);
    if (!r.ok)
        return r;
    if (d.missing)
        return fail(QStringLiteral("%1 isn't connected.").arg(d.name));
    if (!d.holdsApps())
        return fail(QStringLiteral("%1 uses a Windows format, which can't hold apps.").arg(d.name));
    if (d.unlocked)
        return fail(QStringLiteral("%1 is encrypted, so it can't mount before its password is typed.").arg(d.name));
    QString before;
    if (!readFstab(&before))
        return fail(kFstabFailed);
    // Apps need it at the same place at every start.
    if (!d.mountPoint.isEmpty() && !inMedia(d.mountPoint)) {
        r = unmountDisk(d);
        if (!r.ok)
            return r;
        d.mountPoint.clear();
    }
    if (d.mountPoint.isEmpty()) {
        r = mount(uuid, uid, gid);
        if (r.ok)
            r = find(uuid, &d);
        if (!r.ok)
            return r;
    }
    if (d.readOnly)
        return fail(QStringLiteral("Nothing can be written on %1. It may be damaged. The Disks app can check it.").arg(d.name));
    const AppsDisk apps{appsDiskId(uuid), uuid, d.name, d.mountPoint + kAppsFolder};
    if (!makeAppsFolder(d.mountPoint))
        return fail(QStringLiteral("Couldn't make the RoninOS-apps folder on %1.").arg(d.name));
    // greetd waits for it (5 s at most), or the app menu would open without its apps
    if (!writeFstab(fstabWithDisk(before, d, d.mountPoint, uid, gid, QStringLiteral("greetd.service"))))
        return fail(kFstabFailed);
    const bool described = QFile::exists(appsDiskFile(uuid));
    const QString source = env("RONINHUB_FLATPAK_REMOTE", "/usr/share/roninos/flathub.flatpakrepo");
    if (!QDir().mkpath(installationsDir()) || !writeFile(appsDiskFile(uuid), appsDiskConf(apps))
        || run(env("RONINHUB_FLATPAK", "/usr/bin/flatpak"),
               {QStringLiteral("remote-add"), QStringLiteral("--installation=") + apps.id, QStringLiteral("--if-not-exists"), QStringLiteral("flathub"), source}) != 0
        || !QDir().mkpath(QFileInfo(appsDiskChoiceFile()).path()) || !writeFile(appsDiskChoiceFile(), uuid + QLatin1Char('\n'))) {
        if (!described)
            QFile::remove(appsDiskFile(uuid));
        writeFstab(before);
        return fail(failed);
    }
    // Flatpak's own helper reads the installations only when it starts
    systemctl({QStringLiteral("stop"), QStringLiteral("flatpak-system-helper.service")});
    forgetEmptyAppsDisks(uuid);
    return {true, {}};
}

} // namespace DiskJobs
