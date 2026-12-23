#include "disks.h"

#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSet>
#include <QUrl>
#include <algorithm>

#include "boundedrun.h"

namespace {

const QString kMark = QStringLiteral("x-roninhub");  // RoninHub's own lines in fstab carry this option
const QString kName = QStringLiteral("x-roninhub.name=");  // the disk's name, for when it isn't connected

QString env(const char *name, const QString &fallback)
{
    const QString v = qEnvironmentVariable(name);
    return v.isEmpty() ? fallback : v;
}

// "\040" and the like, as fstab and mountinfo write spaces.
QString unescape(const QString &s)
{
    const QByteArray in = s.toUtf8();
    QByteArray out;
    for (qsizetype i = 0; i < in.size(); ++i) {
        bool ok = false;
        const int c = in.at(i) == '\\' && i + 3 < in.size() ? in.mid(i + 1, 3).toInt(&ok, 8) : 0;
        if (ok) {
            out += char(c);
            i += 3;
        } else {
            out += in.at(i);
        }
    }
    return QString::fromUtf8(out);
}

struct FstabLine {
    qsizetype start = 0, end = 0;  // with its newline
    QString spec, target, type;
    QStringList options;
    bool ours() const { return options.contains(kMark); }
};

QList<FstabLine> fstabLines(const QString &fstab)
{
    QList<FstabLine> out;
    for (qsizetype at = 0; at < fstab.size();) {
        const qsizetype nl = fstab.indexOf(QLatin1Char('\n'), at);
        const qsizetype end = nl < 0 ? fstab.size() : nl + 1;
        const QString line = fstab.mid(at, end - at).simplified();
        if (!line.isEmpty() && !line.startsWith(QLatin1Char('#'))) {
            const QStringList f = line.split(QLatin1Char(' '));
            FstabLine l{at, end, unescape(f.value(0)), unescape(f.value(1)), f.value(2), f.value(3).split(QLatin1Char(','))};
            l.spec.remove(QLatin1Char('"'));
            out << l;
        }
        at = end;
    }
    return out;
}

// The device a path leads to: udev's links (/dev/disk/by-id, by-path, by-label...) and /dev/mapper's
// names. Empty when it isn't there.
QString deviceOf(const QString &path)
{
    return path.startsWith(QLatin1Char('/')) ? QFileInfo(path).canonicalFilePath() : QString();
}

// The folders RoninOS itself is made of. A disk mounted in one is part of the system.
bool systemFolder(const QString &path)
{
    if (path == QLatin1String("/") || path == QLatin1String("[SWAP]") || path == QLatin1String("none") || path == QLatin1String("swap")
        || path == QLatin1String("/tmp"))   // someone's disk in a folder of /tmp is theirs
        return true;
    for (const char *top : {"/boot", "/efi", "/home", "/root", "/usr", "/var", "/etc", "/opt", "/srv", "/swap", "/.snapshots", "/nix",
                            "/run/live", "/usr/lib/live"}) {
        const QString t = QLatin1String(top);
        if (path == t || path.startsWith(t + QLatin1Char('/')))
            return true;
    }
    return false;
}

// EFI, BIOS boot, Microsoft reserved, recovery (Windows, HP, Lenovo, Apple), LDM, swap; and the same by MBR number.
bool hiddenPartition(const QString &type)
{
    static const QSet<QString> hidden{
        QStringLiteral("c12a7328-f81f-11d2-ba4b-00a0c93ec93b"), QStringLiteral("21686148-6449-6e6f-744e-656564454649"),
        QStringLiteral("e3c9e316-0b5c-4db8-817d-f92df00215ae"), QStringLiteral("de94bba4-06d1-4d40-a16a-bfd50179d6ac"),
        QStringLiteral("bfbfafe7-a34f-448a-9a5b-6213eb736c22"), QStringLiteral("5265636f-7665-11aa-aa11-00306543ecac"),
        QStringLiteral("5808c8aa-7e8f-42e0-85d2-e1e90434cfb3"), QStringLiteral("0657fd6d-a4ab-43c4-84e5-0933c84b4f4f"),
        QStringLiteral("bc13c2ff-59e6-4262-a352-b275fd6f7172"),   // another Linux's /boot
        QStringLiteral("0xef"), QStringLiteral("0x27"), QStringLiteral("0x12"), QStringLiteral("0x82")};
    return hidden.contains(type.toLower());
}

bool knownFormat(const QString &t)
{
    static const QSet<QString> known{QStringLiteral("ext2"), QStringLiteral("ext3"), QStringLiteral("ext4"), QStringLiteral("btrfs"), QStringLiteral("xfs"),
                                     QStringLiteral("f2fs"), QStringLiteral("ntfs"), QStringLiteral("exfat"), QStringLiteral("vfat")};
    return known.contains(t);
}

QString sizeName(qint64 bytes)
{
    if (bytes >= 950000000000LL)
        return QString::number(bytes / 1e12, 'f', bytes % 1000000000000LL < 100000000000LL ? 0 : 1) + QStringLiteral(" TB disk");
    return QString::number(qMax<qint64>(1, qRound64(bytes / 1e9))) + QStringLiteral(" GB disk");
}

struct Reader {
    QList<FstabLine> fstab;
    QList<Disk> disks;
    QHash<QString, int> byUuid;

    // Returns whether this device, or anything inside it, belongs to the system.
    bool add(const QJsonObject &o, bool inEncrypted)
    {
        const auto text = [&o](const char *key) { return o.value(QLatin1String(key)).toString(); };
        const QString type = text("type"), fstype = text("fstype"), uuid = text("uuid"), path = text("path");
        QStringList mounts;
        for (const auto &m : o.value(QStringLiteral("mountpoints")).toArray())
            if (!m.toString().isEmpty())
                mounts << m.toString();
        bool system = std::any_of(mounts.begin(), mounts.end(), systemFolder);
        bool managed = false, atStart = false;
        const QString device = deviceOf(path);
        for (const auto &l : std::as_const(fstab)) {
            const bool same = l.spec == path || (!device.isEmpty() && deviceOf(l.spec) == device)
                || (!uuid.isEmpty() && l.spec == QLatin1String("UUID=") + uuid)
                || (!text("label").isEmpty() && l.spec == QLatin1String("LABEL=") + text("label"))
                || (!text("partuuid").isEmpty() && l.spec == QLatin1String("PARTUUID=") + text("partuuid"))
                || (!text("partlabel").isEmpty() && l.spec == QLatin1String("PARTLABEL=") + text("partlabel"))
                || (!uuid.isEmpty() && l.spec == QLatin1String("/dev/disk/by-uuid/") + uuid)
                || (!text("partuuid").isEmpty() && l.spec == QLatin1String("/dev/disk/by-partuuid/") + text("partuuid"));
            if (!same)
                continue;
            if (l.ours())
                atStart = true;
            else if (systemFolder(l.target) || l.type == QLatin1String("swap"))
                system = true;
            else
                managed = true;
        }
        const bool crypt = fstype == QLatin1String("crypto_LUKS") || fstype == QLatin1String("BitLocker");
        const QJsonArray children = o.value(QStringLiteral("children")).toArray();
        bool systemInside = false;
        for (const auto &c : children)
            systemInside = add(c.toObject(), inEncrypted || crypt) || systemInside;
        system = system || systemInside;

        const bool skip = type == QLatin1String("rom") || type == QLatin1String("loop") || path.startsWith(QLatin1String("/dev/zram"))
            || uuid.isEmpty() || !(knownFormat(fstype) || (crypt && children.isEmpty())) || hiddenPartition(text("parttype"));
        // a maker's small tools partition; a small USB stick stays
        const bool small = fstype == QLatin1String("vfat") && !o.value(QStringLiteral("hotplug")).toBool() && !o.value(QStringLiteral("rm")).toBool()
            && o.value(QStringLiteral("size")).toInteger() < 1000000000 && mounts.isEmpty();
        if (skip || small)
            return system;
        Disk d;
        d.uuid = uuid;
        d.device = path;
        d.fstype = fstype;
        d.size = o.value(QStringLiteral("fssize")).toInteger(o.value(QStringLiteral("size")).toInteger());
        d.name = text("label").simplified();
        if (d.name.isEmpty())
            d.name = sizeName(o.value(QStringLiteral("size")).toInteger());
        d.system = system;
        d.managed = managed;
        d.encrypted = crypt;
        d.unlocked = inEncrypted && !crypt;
        d.atStart = atStart;
        if (!mounts.isEmpty()) {
            d.mountPoint = mounts.contains(QStringLiteral("/")) ? QStringLiteral("/") : mounts.first();
            d.free = o.value(QStringLiteral("fsavail")).toInteger(-1);
            d.readOnly = o.value(QStringLiteral("ro")).toBool();
        }
        // Two devices with one UUID (a btrfs across disks, or a copied disk): one row, and the
        // system's when either is, as mounting goes by UUID.
        if (const auto it = byUuid.constFind(uuid); it != byUuid.constEnd()) {
            Disk &had = disks[*it];
            const bool sys = had.system || d.system;
            if (had.mountPoint.isEmpty() && !d.mountPoint.isEmpty())
                had = d;
            had.system = sys;
        } else {
            byUuid.insert(uuid, int(disks.size()));
            disks << d;
        }
        return system;
    }
};

} // namespace

bool Disk::holdsApps() const
{
    return fstype.startsWith(QLatin1String("ext")) || fstype == QLatin1String("btrfs") || fstype == QLatin1String("xfs") || fstype == QLatin1String("f2fs");
}

bool Disk::windowsFormat() const
{
    return fstype == QLatin1String("ntfs") || fstype == QLatin1String("exfat") || fstype == QLatin1String("vfat");
}

QStringList lsblkArguments()
{
    return {QStringLiteral("--json"), QStringLiteral("--bytes"), QStringLiteral("--tree"), QStringLiteral("--output"),
            QStringLiteral("PATH,TYPE,UUID,LABEL,FSTYPE,SIZE,FSSIZE,FSAVAIL,MOUNTPOINTS,PARTTYPE,PARTLABEL,PARTUUID,RM,HOTPLUG,RO")};
}

QList<Disk> parseDisks(const QByteArray &lsblkJson, const QString &fstab)
{
    Reader r{fstabLines(fstab), {}, {}};
    for (const auto &d : QJsonDocument::fromJson(lsblkJson).object().value(QStringLiteral("blockdevices")).toArray())
        r.add(d.toObject(), false);
    for (const auto &l : std::as_const(r.fstab)) {
        const QString uuid = l.spec.startsWith(QLatin1String("UUID=")) ? l.spec.mid(5) : QString();
        if (!l.ours() || uuid.isEmpty() || r.byUuid.contains(uuid))
            continue;
        Disk d;
        d.uuid = uuid;
        d.name = l.target.section(QLatin1Char('/'), -1);
        for (const QString &o : l.options)
            if (o.startsWith(kName))
                d.name = QUrl::fromPercentEncoding(o.mid(kName.size()).toUtf8());
        d.fstype = l.type == QLatin1String("ntfs-3g") ? QStringLiteral("ntfs") : l.type;
        d.atStart = d.missing = true;
        r.disks << d;
    }
    std::stable_sort(r.disks.begin(), r.disks.end(), [](const Disk &a, const Disk &b) {
        return a.system != b.system ? a.system : a.name.localeAwareCompare(b.name) < 0;
    });
    return r.disks;
}

QString fstabPath() { return env("RONINHUB_FSTAB", QStringLiteral("/etc/fstab")); }

QList<Disk> readDisks(bool *ok)
{
    int code = -1;
    const QByteArray json = boundedRun(env("RONINHUB_LSBLK", QStringLiteral("/usr/bin/lsblk")), lsblkArguments(), 15000, 8 << 20, &code);
    if (ok)
        *ok = code == 0;
    if (code != 0)
        return {};
    QFile f(fstabPath());
    QList<Disk> disks = parseDisks(json, f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString());
    // lsblk's RO is the device's; a file system mounted read-only on a writable one is in mountinfo
    QFile mounts(env("RONINHUB_MOUNTINFO", QStringLiteral("/proc/self/mountinfo")));
    if (mounts.open(QIODevice::ReadOnly))
        for (const QString &line : QString::fromUtf8(mounts.readAll()).split(QLatin1Char('\n'))) {
            const QStringList w = line.split(QLatin1Char(' '));
            for (Disk &d : disks)
                if (w.size() > 5 && !d.mountPoint.isEmpty() && unescape(w.at(4)) == d.mountPoint
                    && line.section(QStringLiteral(" - "), 1).section(QLatin1Char(' '), 2).split(QLatin1Char(',')).contains(QStringLiteral("ro")))
                    d.readOnly = true;
        }
    return disks;
}

QString mountFolder(const Disk &disk)
{
    QString out;
    for (const QChar c : disk.name)
        out += c.isLetterOrNumber() || c == QLatin1Char('.') || c == QLatin1Char('_') ? c : QLatin1Char('-');
    while (out.startsWith(QLatin1Char('.')) || out.startsWith(QLatin1Char('-')))
        out.remove(0, 1);
    while (out.toUtf8().size() > 60)
        out.chop(1);
    return out.isEmpty() ? QStringLiteral("disk-") + disk.uuid.left(8) : out;
}

QString mountOptions(const Disk &disk, uint uid, uint gid)
{
    QString o = QStringLiteral("nosuid,nodev");
    if (disk.windowsFormat())
        o += QStringLiteral(",uid=%1,gid=%2,umask=022").arg(uid).arg(gid);
    return o;
}

// ntfs-3g by name: `ntfs` can be the kernel's own driver, with other options and other checks.
QString mountType(const QString &fstype) { return fstype == QLatin1String("ntfs") ? QStringLiteral("ntfs-3g") : fstype; }

QString fstabWithoutDisk(const QString &fstab, const QString &uuid)
{
    QString out = fstab;
    const QList<FstabLine> lines = fstabLines(fstab);
    for (auto it = lines.crbegin(); it != lines.crend(); ++it)
        if (it->ours() && it->spec == QLatin1String("UUID=") + uuid)
            out.remove(it->start, it->end - it->start);
    return out;
}

QString fstabWithDisk(const QString &fstab, const Disk &disk, const QString &mountPoint, uint uid, uint gid, const QString &before)
{
    QString out = fstabWithoutDisk(fstab, disk.uuid);
    QString options = mountOptions(disk, uid, gid) + QStringLiteral(",nofail,x-systemd.device-timeout=5s,");
    if (mountPoint.section(QLatin1Char('/'), -1) != disk.name)
        options += kName + QString::fromLatin1(QUrl::toPercentEncoding(disk.name)) + QLatin1Char(',');
    if (!before.isEmpty())
        options += QStringLiteral("x-systemd.before=%1,").arg(before);
    const QString line = QStringLiteral("UUID=%1 %2 %3 %4 0 0\n").arg(disk.uuid, mountPoint, mountType(disk.fstype), options + kMark);
    // After the last newline: a file that doesn't end in one keeps its last line last, so taking
    // RoninHub's line out again leaves the file exactly as it was.
    out.insert(out.lastIndexOf(QLatin1Char('\n')) + 1, line);
    return out;
}

QString fstabMountPoint(const QString &fstab, const QString &uuid)
{
    for (const auto &l : fstabLines(fstab))
        if (l.ours() && l.spec == QLatin1String("UUID=") + uuid)
            return l.target;
    return {};
}

bool isMountPoint(const QString &path)
{
    QFile f(env("RONINHUB_MOUNTINFO", QStringLiteral("/proc/self/mountinfo")));
    if (path.isEmpty() || !f.open(QIODevice::ReadOnly))
        return false;
    for (const QString &line : QString::fromUtf8(f.readAll()).split(QLatin1Char('\n')))
        if (unescape(line.section(QLatin1Char(' '), 4, 4)) == path)
            return true;
    return false;
}
