#include <QTemporaryDir>
#include <QtTest>
#include <unistd.h>

#include "appsdisks.h"
#include "diskjobs.h"
#include "disks.h"

namespace {
QString text(const QString &path)
{
    QFile f(path);
    return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
}
void write(const QString &path, const QString &t, bool program = false)
{
    QDir().mkpath(QFileInfo(path).path());
    QFile f(path);
    if (f.open(QIODevice::WriteOnly | QIODevice::Truncate))
        f.write(t.toUtf8());
    f.close();
    if (program)
        f.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
}
const QString kBase = QStringLiteral("UUID=root / btrfs defaults 0 0\nUUID=mine /data ext4 defaults 0 2");  // no newline at the end
} // namespace

// The helper's work on disks, over a stand-in PC: `mounts` ("<uuid> <folder>" lines) is what is
// mounted, and lsblk, systemctl, systemd-mount, ntfs-3g.probe and flatpak are scripts
// (fixtures/disks/pc) that read and change it and write their arguments to `log`.
class TstDiskJobs : public QObject
{
    Q_OBJECT
    QTemporaryDir *dir = nullptr;
    QString p(const char *name) const { return dir->path() + QLatin1Char('/') + QLatin1String(name); }
    QString media(const char *name) const { return p("media/") + QLatin1String(name); }
    QString log() const { return text(p("log")); }
    QString fstab() const { return text(p("fstab")); }

private slots:
    void init()
    {
        dir = new QTemporaryDir;
        const QString S = dir->path();
        write(p("fstab"), kBase);
        write(p("mounts"), "root /\n");
        QDir().mkpath(p("media"));
        for (const char *script : {"lsblk", "sync", "systemd-mount", "systemctl", "probe", "flatpak"})
            write(p(script), text(QStringLiteral(FIXTURES "/disks/pc/") + QLatin1String(script)).replace(QLatin1String("@S@"), S), true);
        QProcess::execute(p("sync"), {});
        for (const auto &[name, file] : {std::pair{"RONINHUB_LSBLK", "lsblk"}, {"RONINHUB_FSTAB", "fstab"}, {"RONINHUB_MOUNTINFO", "mountinfo"}, {"RONINHUB_MEDIA", "media"},
                                         {"RONINHUB_SYSTEMCTL", "systemctl"}, {"RONINHUB_SYSTEMD_MOUNT", "systemd-mount"}, {"RONINHUB_NTFS_PROBE", "probe"},
                                         {"RONINHUB_FLATPAK", "flatpak"}, {"RONINHUB_INSTALLATIONS_D", "installations.d"}, {"RONINHUB_STATE_DIR", "state"}})
            qputenv(name, QFile::encodeName(p(file)));
    }
    void cleanup() { delete dir; }

    void a_disk_mounts_in_a_folder_with_its_name_and_unmounts()
    {
        auto r = DiskJobs::mount("games", 1000, 1000);
        QVERIFY2(r.ok, qPrintable(r.message));
        QCOMPARE(log(), QStringLiteral("systemd-mount --no-ask-password --quiet --collect --fsck=no --type=ext4 --options=nosuid,nodev /dev/games %1\n").arg(media("My-Games")));
        QCOMPARE(fstab(), kBase);
        // the other disk of that name gets a folder of its own
        QVERIFY(DiskJobs::mount("other", 1000, 1000).ok);
        QVERIFY(isMountPoint(media("My-Games-2")));
        // mounted already: nothing to do
        QVERIFY(DiskJobs::mount("games", 1000, 1000).ok);
        QCOMPARE(log().count("systemd-mount"), 2);
        r = DiskJobs::unmount("games");
        QVERIFY2(r.ok, qPrintable(r.message));
        QVERIFY(!isMountPoint(media("My-Games")) && !QFile::exists(media("My-Games")));
    }
    void a_folder_with_someones_files_is_never_mounted_over()
    {
        write(media("My-Games/notes.txt"), "mine");
        QVERIFY(DiskJobs::mount("games", 1000, 1000).ok);
        QVERIFY(isMountPoint(media("My-Games-2")));
        QCOMPARE(text(media("My-Games/notes.txt")), QStringLiteral("mine"));
    }
    void the_systems_disks_are_refused_data()
    {
        QTest::addColumn<QString>("uuid");
        QTest::newRow("RoninOS's") << "root";
        QTest::newRow("someone's own fstab line") << "mine";
        QTest::newRow("locked") << "lock";
        QTest::newRow("not there") << "nothing";
        QTest::newRow("empty") << "";
        QTest::newRow("not a uuid") << "games /x ext4 defaults 0 0\n#";
    }
    void the_systems_disks_are_refused()
    {
        QFETCH(QString, uuid);
        QVERIFY(!DiskJobs::mount(uuid, 1000, 1000).ok);
        QVERIFY(!DiskJobs::unmount(uuid).ok);
        QVERIFY(!DiskJobs::setAtStart(uuid, true, 1000, 1000).ok);
        QVERIFY(!DiskJobs::setAtStart(uuid, false, 1000, 1000).ok);
        if (!uuid.isEmpty())   // empty is the main disk there
            QVERIFY(!DiskJobs::setAppsDisk(uuid, 1000, 1000).ok);
        QCOMPARE(log(), QString());
        QCOMPARE(fstab(), kBase);
    }
    void windows_left_half_open_is_never_forced()
    {
        for (const char *state : {"14", "15"}) {
            write(p("probe-says"), QLatin1String(state));
            const auto r = DiskJobs::mount("win", 1000, 1000);
            QVERIFY(!r.ok);
            QCOMPARE(r.message, QStringLiteral("Windows didn't shut down fully. Start Windows, choose Restart, then try again."));
            QVERIFY(!DiskJobs::setAtStart("win", true, 1000, 1000).ok);
        }
        QVERIFY(!log().contains("systemd-mount"));
        QCOMPARE(fstab(), kBase);
        write(p("probe-says"), "0");
        QVERIFY(DiskJobs::mount("win", 1001, 1002).ok);
        QVERIFY(log().contains("probe --readwrite /dev/win\n"));
        QVERIFY(log().contains("--type=ntfs-3g --options=nosuid,nodev,uid=1001,gid=1002,umask=022 /dev/win"));
    }
    void a_disk_in_use_says_which_app_uses_it()
    {
        QVERIFY(DiskJobs::mount("games", 1000, 1000).ok);
        write(p("busy"), "");
        QCOMPARE(DiskJobs::unmount("games").message, QStringLiteral("My Games is in use. Close the apps that use it and try again."));
        QFile open(media("My-Games/save"));
        QVERIFY(open.open(QIODevice::WriteOnly));
        QCOMPARE(DiskJobs::unmount("games").message, QStringLiteral("My Games is in use by tst_diskjobs. Close it and try again."));
        QVERIFY(isMountPoint(media("My-Games")));
        // A sandboxed app holds the disk through a mount of its own: the system would unmount it
        // and say nothing, with the app still on it (VM, 2026-12-22). So it isn't even tried.
        QVERIFY(QFile::remove(p("busy")));
        const QString before = log();
        QCOMPARE(DiskJobs::unmount("games").message, QStringLiteral("My Games is in use by tst_diskjobs. Close it and try again."));
        QCOMPARE(log(), before);
        QVERIFY(isMountPoint(media("My-Games")));
        // bwrap is only an app's sandbox: named when nothing else is
        QVERIFY(QFile::copy(QStandardPaths::findExecutable("sleep"), p("bwrap")));
        QProcess sandbox;
        sandbox.setWorkingDirectory(media("My-Games"));
        sandbox.start(p("bwrap"), {"60"});
        QVERIFY(sandbox.waitForStarted());
        QCOMPARE(DiskJobs::unmount("games").message, QStringLiteral("My Games is in use by tst_diskjobs. Close it and try again."));
        open.close();
        QVERIFY(open.remove());
        QCOMPARE(DiskJobs::unmount("games").message, QStringLiteral("My Games is in use by bwrap. Close it and try again."));
        sandbox.kill();
        QVERIFY(sandbox.waitForFinished());
        QVERIFY(DiskJobs::unmount("games").ok);
    }
    void mount_at_start_writes_fstab_and_off_puts_it_back()
    {
        auto r = DiskJobs::setAtStart("games", true, 1000, 1000);
        QVERIFY2(r.ok, qPrintable(r.message));
        QVERIFY(isMountPoint(media("My-Games")));   // now too
        QVERIFY(fstab().contains("UUID=games " + media("My-Games") + " ext4 nosuid,nodev,nofail,x-systemd.device-timeout=5s,x-roninhub.name=My%20Games,x-roninhub 0 0\n"));
        QVERIFY(log().endsWith("systemctl daemon-reload\n"));
        QCOMPARE(QFile::permissions(p("fstab")) & QFile::Permissions(0x7777), QFile::ReadOwner | QFile::WriteOwner | QFile::ReadUser | QFile::WriteUser | QFile::ReadGroup | QFile::ReadOther);
        // unmounted by hand it keeps its folder and line, and mounts there again
        QVERIFY(DiskJobs::unmount("games").ok);
        QVERIFY(QFile::exists(media("My-Games")));
        QVERIFY(DiskJobs::mount("games", 1000, 1000).ok);
        QVERIFY(log().endsWith("systemctl start " + media("My-Games") + "\n"));
        r = DiskJobs::setAtStart("games", false, 1000, 1000);
        QVERIFY2(r.ok, qPrintable(r.message));
        QCOMPARE(fstab(), kBase);
        QVERIFY(isMountPoint(media("My-Games")));   // still mounted until it is unmounted
    }
    void a_disk_that_cannot_mount_never_gets_into_fstab()
    {
        write(p("broken"), "");
        const auto r = DiskJobs::setAtStart("games", true, 1000, 1000);
        QVERIFY(!r.ok);
        QCOMPARE(r.message, QStringLiteral("Couldn't mount My Games. It may be damaged. The Disks app can check it."));
        QCOMPARE(fstab(), kBase);
        QVERIFY(!QFile::exists(media("My-Games")));
    }
    void an_fstab_that_cannot_be_read_is_never_written()
    {
        QVERIFY(DiskJobs::mount("games", 1000, 1000).ok);
        QFile f(p("fstab"));
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        const QByteArray odd = "# caf\xe9\nUUID=root / btrfs defaults 0 0\n";
        f.write(odd);
        f.close();
        QVERIFY(!DiskJobs::setAtStart("games", true, 1000, 1000).ok);
        QVERIFY(f.open(QIODevice::ReadOnly));
        QCOMPARE(f.readAll(), odd);
        f.close();
        QVERIFY(QFile::remove(p("fstab")));
        QVERIFY(!DiskJobs::setAtStart("games", true, 1000, 1000).ok);
        QVERIFY(!QFile::exists(p("fstab")));
    }
    void a_disk_that_is_not_connected_can_still_be_forgotten()
    {
        QVERIFY(DiskJobs::setAtStart("games", true, 1000, 1000).ok);
        write(p("mounts"), "root /\n");
        QProcess::execute(p("sync"), {});
        write(p("gone-games"), "");
        QCOMPARE(DiskJobs::mount("games", 1000, 1000).message, QStringLiteral("My Games isn't connected."));
        QVERIFY(DiskJobs::setAtStart("games", false, 1000, 1000).ok);
        QCOMPARE(fstab(), kBase);
    }

    void apps_go_to_another_disk_and_back()
    {
        auto r = DiskJobs::setAppsDisk("games", 1000, 1000);
        QVERIFY2(r.ok, qPrintable(r.message));
        QCOMPARE(chosenAppsDisk(), QStringLiteral("games"));
        // there at every start, before the login screen
        QVERIFY(fstab().contains(",x-systemd.before=greetd.service,x-roninhub"));
        const QList<AppsDisk> d = appsDisks();
        QCOMPARE(d.size(), 1);
        QCOMPARE(d.first().id, QStringLiteral("roninhub-games"));
        QCOMPARE(d.first().name, QStringLiteral("My Games"));
        QCOMPARE(d.first().path, media("My-Games") + "/RoninOS-apps/flatpak");
        QVERIFY(d.first().ready() && QFileInfo(d.first().path).isDir());
        QVERIFY(log().contains("flatpak remote-add --installation=roninhub-games --if-not-exists flathub /usr/share/roninos/flathub.flatpakrepo\n"));
        QVERIFY(log().endsWith("systemctl stop flatpak-system-helper.service\n"));
        // it must keep mounting at start while apps go there
        QCOMPARE(DiskJobs::setAtStart("games", false, 1000, 1000).message, QStringLiteral("New apps install on My Games. Choose another disk in Settings first."));
        // back to the main disk: with an app on it, the disk stays known
        write(d.first().path + "/app/org.example.App/current", "");
        QVERIFY(DiskJobs::setAppsDisk({}, 1000, 1000).ok);
        QVERIFY(chosenAppsDisk().isEmpty());
        QCOMPARE(appsDisks().size(), 1);
        QVERIFY(QDir(d.first().path + "/app").removeRecursively());
        QVERIFY(DiskJobs::setAppsDisk({}, 1000, 1000).ok);
        QVERIFY(appsDisks().isEmpty());
    }
    void a_disk_that_cannot_hold_apps_is_refused()
    {
        QCOMPARE(DiskJobs::setAppsDisk("win", 1000, 1000).message, QStringLiteral("Windows uses a Windows format, which can't hold apps."));
        write(p("ro-games"), "");
        QVERIFY(DiskJobs::setAppsDisk("games", 1000, 1000).message.startsWith("Nothing can be written on My Games."));
        QCOMPARE(fstab(), kBase);
        QVERIFY(chosenAppsDisk().isEmpty() && appsDisks().isEmpty());
    }
    // A link on the disk must not lead the root helper into another folder.
    void a_link_on_the_disk_is_not_followed()
    {
        QVERIFY(DiskJobs::mount("games", 1000, 1000).ok);
        QDir().mkpath(p("elsewhere"));
        QVERIFY(QFile::link(p("elsewhere"), media("My-Games") + "/RoninOS-apps"));
        QVERIFY(!DiskJobs::setAppsDisk("games", 1000, 1000).ok);
        QVERIFY(QDir(p("elsewhere")).isEmpty());
        QCOMPARE(fstab(), kBase);
    }
    void a_failed_change_leaves_everything_as_it_was()
    {
        write(p("flatpak-fails"), "");
        QVERIFY(!DiskJobs::setAppsDisk("games", 1000, 1000).ok);
        QCOMPARE(fstab(), kBase);
        QVERIFY(chosenAppsDisk().isEmpty() && appsDisks().isEmpty());
    }
};

QTEST_GUILESS_MAIN(TstDiskJobs)
#include "tst_diskjobs.moc"
