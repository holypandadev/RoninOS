#include <QtTest>

#include "disks.h"

namespace {
const QString kGames = QStringLiteral("dec25147-0000-4752-b7a0-6e90a3864bcb");
const QString kWindows = QStringLiteral("F0D2D424D2D30001");
const QString kSystem = QStringLiteral("257d721f-0000-410a-8862-79994febbaef");

QByteArray read(const char *name)
{
    QFile f(QStringLiteral(FIXTURES "/disks/") + QLatin1String(name));
    return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray();
}
Disk byUuid(const QList<Disk> &disks, const QString &uuid)
{
    for (const Disk &d : disks)
        if (d.uuid == uuid)
            return d;
    return {};
}
QStringList names(const QList<Disk> &disks)
{
    QStringList out;
    for (const Disk &d : disks)
        out << d.name;
    return out;
}
} // namespace

// lsblk.json has the shape `lsblk --json --bytes --tree` (util-linux 2.41) gives on a PC with Windows,
// a second disk and a USB disk; its ids are made up.
class TstDisks : public QObject
{
    Q_OBJECT
private slots:
    void the_list_has_the_disks_a_person_knows()
    {
        const QList<Disk> d = parseDisks(read("lsblk.json"), QString::fromUtf8(read("fstab")));
        // no EFI, recovery, reserved, tools partition, disc, loop or zram
        QCOMPARE(names(d), (QStringList{"RoninOS", "1 TB disk", "My Games", "Windows"}));
        QVERIFY(byUuid(d, kSystem).system);
        QCOMPARE(byUuid(d, kSystem).free, 412000000000LL);
        const Disk games = byUuid(d, kGames);
        QVERIFY(games.changeable() && games.holdsApps() && !games.atStart);
        QCOMPARE(games.mountPoint, QStringLiteral("/media/My-Games"));
        QCOMPARE(games.free, 1600000000000LL);
        const Disk windows = byUuid(d, kWindows);
        QVERIFY(windows.changeable() && windows.windowsFormat() && !windows.holdsApps());
        QCOMPARE(windows.free, -1LL);
        QVERIFY(d.at(1).encrypted && !d.at(1).changeable());
    }

    // fstab may name a disk through any link udev makes, or by a label with a space: it is that disk's
    // line all the same, so RoninHub adds no second one and leaves the system's alone (review 23 Dec).
    void fstab_names_a_disk_in_any_way_data()
    {
        QTest::addColumn<QString>("spec");
        QTest::newRow("by-id") << "%1/by-id/ata-DISK_SERIAL-part1";
        QTest::newRow("by-path") << "%1/by-path/pci-0000:00:17.0-ata-2-part1";
        QTest::newRow("by-label") << "%1/by-label/My\\x20Games";
        QTest::newRow("by-partlabel") << "%1/by-partlabel/games";
        QTest::newRow("label with a space") << "LABEL=My\\040Games";
    }
    void fstab_names_a_disk_in_any_way()
    {
        QFETCH(QString, spec);
        QTemporaryDir dev;
        const QString disk = dev.filePath("sdb1");
        QFile node(disk);
        QVERIFY(node.open(QIODevice::WriteOnly));
        for (const char *l : {"by-id/ata-DISK_SERIAL-part1", "by-path/pci-0000:00:17.0-ata-2-part1", "by-label/My\\x20Games", "by-partlabel/games"}) {
            const QString link = dev.filePath(QString::fromLatin1(l));
            QVERIFY(QDir().mkpath(QFileInfo(link).path()));
            QVERIFY(QFile::link("../sdb1", link));
        }
        const QByteArray lsblk = read("lsblk.json").replace("/dev/sdb1", disk.toUtf8());
        QVERIFY(lsblk.contains(disk.toUtf8()));
        if (spec.contains("%1"))
            spec = spec.arg(dev.path());
        const Disk theirs = byUuid(parseDisks(lsblk, spec + " /data ext4 defaults 0 2\n"), kGames);
        QVERIFY(theirs.managed && !theirs.changeable());
        QVERIFY(byUuid(parseDisks(lsblk, spec + " /home ext4 defaults 0 2\n"), kGames).system);
        QVERIFY(!byUuid(parseDisks(lsblk, "/dev/disk/by-id/another /data ext4 defaults 0 2\n"), kGames).managed);
    }

    // Everything RoninOS is made of, however fstab names it and whether or not it is mounted.
    void the_system_is_protected_data()
    {
        QTest::addColumn<QString>("line");
        QTest::addColumn<bool>("system");
        QTest::newRow("home by uuid") << "UUID=" + kGames + " /home ext4 defaults 0 2" << true;
        QTest::newRow("quoted") << "UUID=\"" + kGames + "\" /var ext4 defaults 0 2" << true;
        QTest::newRow("by device") << "/dev/sdb1 /boot ext4 defaults 0 2" << true;
        QTest::newRow("by label") << "PARTUUID=d0000000-0000-4474-9ca7-21ad513a9fb5 /usr ext4 defaults 0 2" << true;
        QTest::newRow("swap") << "/dev/disk/by-uuid/" + kGames + " none swap sw 0 0" << true;
        QTest::newRow("tmp") << "UUID=" + kGames + " /tmp ext4 defaults 0 2" << true;
        QTest::newRow("a folder in tmp") << "UUID=" + kGames + " /tmp/mine ext4 defaults 0 2" << false;
        QTest::newRow("someone's own folder") << "UUID=" + kGames + " /data ext4 defaults 0 2" << false;
    }
    void the_system_is_protected()
    {
        QFETCH(QString, line);
        QFETCH(bool, system);
        QByteArray json = read("lsblk.json");
        json.replace("\"/media/My-Games\"", "");
        const Disk d = byUuid(parseDisks(json, line + "\n"), kGames);
        QCOMPARE(d.system, system);
        QCOMPARE(d.managed, !system);
        QVERIFY(!d.changeable());
    }

    // The system inside LUKS: neither the lock nor what is in it is offered.
    void a_system_on_an_encrypted_disk_is_protected()
    {
        const QByteArray json = R"({"blockdevices":[{"path":"/dev/sda","type":"disk","children":[
            {"path":"/dev/sda1","type":"part","uuid":"lock","fstype":"crypto_LUKS","size":100,"mountpoints":[],"children":[
              {"path":"/dev/mapper/root","type":"crypt","uuid":"root","fstype":"ext4","size":90,"mountpoints":["/"]}]},
            {"path":"/dev/sda2","type":"part","uuid":"lock2","fstype":"crypto_LUKS","size":100,"mountpoints":[],"children":[
              {"path":"/dev/mapper/data","type":"crypt","uuid":"data","label":"Data","fstype":"ext4","size":90,"mountpoints":[]}]}]}]})";
        const QList<Disk> d = parseDisks(json, {});
        QCOMPARE(d.size(), 2);
        QVERIFY(byUuid(d, "root").system);
        QVERIFY(byUuid(d, "data").changeable() && byUuid(d, "data").unlocked);
    }

    // A copy of the system's disk has its UUID: mounting goes by UUID, so neither is touched.
    void a_copy_of_the_system_disk_is_protected()
    {
        for (const bool copyFirst : {true, false}) {
            const QByteArray copy = R"({"path":"/dev/sda1","type":"part","uuid":"same","fstype":"ext4","size":90,"mountpoints":[]})";
            const QByteArray sys = R"({"path":"/dev/sdb1","type":"part","uuid":"same","fstype":"ext4","size":90,"mountpoints":["/"]})";
            const QList<Disk> d = parseDisks("{\"blockdevices\":[" + (copyFirst ? copy + "," + sys : sys + "," + copy) + "]}", {});
            QCOMPARE(d.size(), 1);
            QVERIFY(d.first().system);
        }
    }

    void a_disk_goes_into_fstab_so_it_never_stops_the_start()
    {
        const Disk games = byUuid(parseDisks(read("lsblk.json"), {}), kGames);
        const QString before = QString::fromUtf8(read("fstab"));
        const QString after = fstabWithDisk(before, games, "/media/My-Games", 1000, 1000);
        QCOMPARE(after, before + "UUID=" + kGames + " /media/My-Games ext4 nosuid,nodev,nofail,x-systemd.device-timeout=5s,x-roninhub.name=My%20Games,x-roninhub 0 0\n");
        QVERIFY(byUuid(parseDisks(read("lsblk.json"), after), kGames).atStart);
        QCOMPARE(fstabMountPoint(after, kGames), QStringLiteral("/media/My-Games"));
        QVERIFY(fstabMountPoint(before, kSystem).isEmpty());
        // twice is one line
        QCOMPARE(fstabWithDisk(after, games, "/media/My-Games", 1000, 1000), after);
        // the login screen waits for the disk apps are on
        QVERIFY(fstabWithDisk(before, games, "/media/My-Games", 1000, 1000, "greetd.service").contains(",x-systemd.before=greetd.service,"));
    }

    void a_windows_disk_belongs_to_who_mounts_it()
    {
        const Disk w = byUuid(parseDisks(read("lsblk.json"), {}), kWindows);
        const QString after = fstabWithDisk({}, w, "/media/Windows", 1001, 1002);
        QCOMPARE(after, "UUID=" + kWindows + " /media/Windows ntfs-3g nosuid,nodev,uid=1001,gid=1002,umask=022,nofail,x-systemd.device-timeout=5s,x-roninhub 0 0\n");
    }

    // Off leaves fstab byte for byte as it was, whatever it looked like.
    void turning_it_off_leaves_fstab_as_it_was_data()
    {
        QTest::addColumn<QString>("fstab");
        const QString real = QString::fromUtf8(read("fstab"));
        QTest::newRow("RoninOS's") << real;
        QTest::newRow("no newline at the end") << real.chopped(1);
        QTest::newRow("empty") << QString();
        QTest::newRow("one line, no newline") << "UUID=x / ext4 defaults 0 1";
        QTest::newRow("blank lines, tabs, comments") << "\n\n#a\n\tUUID=x\t/\text4\tdefaults 0 1  \n\n# b";
        QTest::newRow("Windows newlines") << "UUID=x / ext4 defaults 0 1\r\n";
        QTest::newRow("someone's own line of the same disk") << "UUID=" + kGames + " /data ext4 defaults 0 2\n";
    }
    void turning_it_off_leaves_fstab_as_it_was()
    {
        QFETCH(QString, fstab);
        const QList<Disk> all = parseDisks(read("lsblk.json"), {});
        const QString one = fstabWithDisk(fstab, byUuid(all, kGames), "/media/My-Games", 1000, 1000);
        const QString two = fstabWithDisk(one, byUuid(all, kWindows), "/media/Windows", 1000, 1000);
        QVERIFY(one != fstab && two != one);
        QCOMPARE(fstabWithoutDisk(two, kWindows), one);
        QCOMPARE(fstabWithoutDisk(fstabWithoutDisk(two, kGames), kWindows), fstab);
        QCOMPARE(fstabWithoutDisk(fstab, kGames), fstab);
    }

    void a_disk_that_is_not_connected_stays_in_the_list()
    {
        const QList<Disk> all = parseDisks(read("lsblk.json"), {});
        const QString fstab = fstabWithDisk({}, byUuid(all, kWindows), "/media/Windows", 1000, 1000);
        const QList<Disk> d = parseDisks(R"({"blockdevices":[]})", fstab);
        QCOMPARE(d.size(), 1);
        QVERIFY(d.first().missing && d.first().atStart && d.first().changeable());
        QCOMPARE(d.first().name, QStringLiteral("Windows"));
        QCOMPARE(d.first().fstype, QStringLiteral("ntfs"));
        // and keeps its own name, not its folder's
        for (const QString &name : {QStringLiteral("My Games"), QString::fromUtf8("Música, 100% #1\\040")}) {
            Disk one = byUuid(all, kGames);
            one.name = name;
            const QString line = fstabWithDisk({}, one, "/media/x", 1000, 1000);
            QCOMPARE(line.count(' '), 5);
            QCOMPARE(parseDisks(R"({"blockdevices":[]})", line).value(0).name, name);
        }
    }

    void a_folder_name_is_safe_data()
    {
        QTest::addColumn<QString>("name");
        QTest::addColumn<QString>("folder");
        QTest::newRow("spaces") << "My Games" << "My-Games";
        QTest::newRow("slashes") << "../../etc" << "etc";
        QTest::newRow("only dots") << ".." << "disk-12345678";
        QTest::newRow("options") << "a b,c\\040\n" << "a-b-c-040-";
        QTest::newRow("accents") << QString::fromUtf8("Música") << QString::fromUtf8("Música");
        QTest::newRow("dash first") << "-rf" << "rf";
    }
    void a_folder_name_is_safe()
    {
        QFETCH(QString, name);
        QFETCH(QString, folder);
        Disk d;
        d.uuid = "12345678-aaaa";
        d.name = name;
        QCOMPARE(mountFolder(d), folder);
    }
};

QTEST_GUILESS_MAIN(TstDisks)
#include "tst_disks.moc"
