#pragma once
#include <QByteArray>
#include <QList>
#include <QString>
#include <QStringList>

// This PC's disks as RoninHub shows them, read from lsblk and /etc/fstab. The window and the root
// helper read them with the same code, so what the window offers is what the helper allows.

struct Disk {
    QString uuid;        // the file system's; the key for everything
    QString name;        // its label, or a plain name made from its size
    QString device;      // /dev/sdb1; empty when it isn't connected
    QString fstype;
    QString mountPoint;  // empty: not mounted
    qint64 size = 0;
    qint64 free = -1;    // -1: not known (not mounted)
    bool system = false;     // RoninOS uses it: never touched
    bool managed = false;    // someone else's line in /etc/fstab mounts it: left alone
    bool encrypted = false;  // locked (LUKS, BitLocker)
    bool unlocked = false;   // an open encrypted disk: it can't mount at start
    bool readOnly = false;   // mounted, but nothing can be written
    bool atStart = false;    // RoninHub's line in /etc/fstab mounts it
    bool missing = false;    // RoninHub's line names it, but it isn't connected
    bool operator==(const Disk &) const = default;

    // The formats that can hold Flatpak apps (links, owners and permissions).
    bool holdsApps() const;
    bool windowsFormat() const;  // no owners in it: the person who mounts it owns the files
    // Mount, unmount and mount at start are RoninHub's to do.
    bool changeable() const { return !system && !managed && !encrypted; }
};

// The arguments for lsblk that parseDisks() reads.
QStringList lsblkArguments();
// Every file system a person could want, RoninOS's own first, then by name. Left out: EFI, recovery
// and reserved partitions, swap, optical discs, and formats RoninOS doesn't mount.
QList<Disk> parseDisks(const QByteArray &lsblkJson, const QString &fstab);
// Reads the real ones ($RONINHUB_LSBLK and $RONINHUB_FSTAB in tests). *ok false: lsblk failed.
QList<Disk> readDisks(bool *ok = nullptr);

// What RoninHub asks its root helper to do with a disk.
class Job;
struct IDiskHelper {
    virtual ~IDiskHelper() = default;
    virtual Job *mountDisk(const QString &uuid) = 0;
    virtual Job *unmountDisk(const QString &uuid) = 0;
    virtual Job *setDiskAtStart(const QString &uuid, bool on) = 0;
    virtual Job *setAppsDisk(const QString &uuid) = 0;  // empty: the main disk
};

QString fstabPath();

// A folder name made from a disk's name: letters, digits and . _ - only; never empty or hidden.
QString mountFolder(const Disk &disk);
// The mount options, for the person `uid`/`gid`.
QString mountOptions(const Disk &disk, uint uid, uint gid);
// The type to mount it with.
QString mountType(const QString &fstype);

// fstab with one line more, RoninHub's, that mounts the disk at start; before = units that wait for
// it (greetd for the disk apps are on). An older RoninHub line of the same disk is replaced.
QString fstabWithDisk(const QString &fstab, const Disk &disk, const QString &mountPoint, uint uid, uint gid,
                      const QString &before = {});
// fstab without RoninHub's line for that disk; everything else byte for byte.
QString fstabWithoutDisk(const QString &fstab, const QString &uuid);
// Where RoninHub's line mounts the disk; empty without one.
QString fstabMountPoint(const QString &fstab, const QString &uuid);

// What is mounted exactly there, from /proc/self/mountinfo ($RONINHUB_MOUNTINFO in tests).
bool isMountPoint(const QString &path);
