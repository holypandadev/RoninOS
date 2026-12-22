#include <QSignalSpy>
#include <QTemporaryDir>
#include <QtTest>

#include "appsdisks.h"
#include "disklist.h"
#include "fakes.h"

namespace {
Disk disk(const char *uuid, const char *name, const char *fstype, const QString &at = {})
{
    Disk d;
    d.uuid = QLatin1String(uuid);
    d.name = QLatin1String(name);
    d.fstype = QLatin1String(fstype);
    d.size = 500000000000;
    d.mountPoint = at;
    d.free = at.isEmpty() ? -1 : 200000000000;
    return d;
}
void write(const QString &path, const QString &t)
{
    QDir().mkpath(QFileInfo(path).path());
    QFile f(path);
    if (f.open(QIODevice::WriteOnly | QIODevice::Truncate))
        f.write(t.toUtf8());
}
} // namespace

class TstDiskList : public QObject
{
    Q_OBJECT
    QTemporaryDir dir;
    QString at() const { return dir.path() + "/media/Games"; }
    AppsDisk games() const { return {"roninhub-games", "games", "Games", at() + kAppsFolder}; }
    void mounted(bool on) { write(dir.path() + "/mountinfo", on ? "1 1 8:1 / " + at() + " rw - ext4 /dev/x rw\n" : QString()); }

private slots:
    void init()
    {
        qputenv("RONINHUB_INSTALLATIONS_D", QFile::encodeName(dir.path() + "/installations.d"));
        qputenv("RONINHUB_STATE_DIR", QFile::encodeName(dir.path() + "/state"));
        qputenv("RONINHUB_MOUNTINFO", QFile::encodeName(dir.path() + "/mountinfo"));
        mounted(true);
    }
    void cleanup()
    {
        for (const char *d : {"/installations.d", "/state", "/media", "/data"})
            QDir(dir.path() + QLatin1String(d)).removeRecursively();
    }

    void the_choices_say_why_a_disk_cannot_hold_apps()
    {
        FakeDiskHelper helper;
        FakeCommands cmd;
        Disk crypt = disk("open", "Vault", "ext4", "/media/Vault"), ro = disk("ro", "Old", "ext4", "/media/Old");
        crypt.unlocked = ro.readOnly = true;
        DiskList list(&helper, &cmd, [=](bool *ok) { *ok = true; return QList<Disk>{disk("win", "Windows", "ntfs"), crypt, ro, disk("games", "Games", "btrfs")}; });
        QCOMPARE(list.appsChoices().size(), 1);   // the main disk, before anything is read
        QVERIFY(!list.loaded());
        QSignalSpy changed(&list, &DiskList::changed);
        list.refresh();
        QVERIFY(changed.wait());
        QStringList got;
        for (const QVariant &v : list.appsChoices())
            got << v.toMap().value("name").toString() + "|" + v.toMap().value("detail").toString() + "|" + (v.toMap().value("enabled").toBool() ? "yes" : "no");
        QCOMPARE(got, (QStringList{"This PC's main disk||yes", "Windows|Can't hold apps: it uses a Windows format|no", "Vault|Can't hold apps: it is encrypted|no",
                                   "Old|Can't hold apps: nothing can be written on it|no", "Games|500 GB|yes"}));
        // nothing new: the page is not drawn again
        changed.clear();
        list.refresh();
        QVERIFY(!changed.wait(300));
    }

    void a_disk_with_apps_says_how_many_and_tells_when_it_leaves()
    {
        write(appsDiskFile("games"), appsDiskConf(games()));
        write(appsDiskChoiceFile(), "games\n");
        write(games().path + "/app/org.example.One/current", "");
        write(games().path + "/app/org.example.Two/current", "");
        QDir().mkpath(games().path + "/app/org.example.Removed");
        FakeDiskHelper helper;
        FakeCommands cmd;
        QList<Disk> now{disk("games", "Games", "ext4", at())};
        DiskList list(&helper, &cmd, [&now](bool *ok) { *ok = true; return now; });
        QSignalSpy moved(&list, &DiskList::appsMoved), changed(&list, &DiskList::changed);
        list.refresh();
        QVERIFY(changed.wait());
        const QVariantMap row = list.others().first().toMap();
        QCOMPARE(row.value("apps").toInt(), 2);
        QCOMPARE(row.value("detail").toString(), QString::fromUtf8("200 GB free of 500 GB · New apps go here"));
        QCOMPARE(moved.size(), 0);
        mounted(false);
        now[0].mountPoint.clear();
        list.refresh();
        QVERIFY(moved.wait());
    }

    // The launchers go where the app menu already looks, as links; nobody else's file is touched.
    void apps_on_a_disk_are_in_the_app_menu()
    {
        const QString data = dir.path() + "/data", exports = games().path + "/exports/share";
        write(appsDiskFile("games"), appsDiskConf(games()));
        write(exports + "/applications/org.example.One.desktop", "one");
        write(exports + "/applications/org.example.Mine.desktop", "theirs");
        write(exports + "/applications/mimeinfo.cache", "x");
        write(exports + "/icons/hicolor/scalable/apps/org.example.One.svg", "icon");
        write(exports + "/dbus-1/services/org.example.One.service", "service");
        write(data + "/applications/org.example.Mine.desktop", "mine");
        const QString link = data + "/applications/org.example.One.desktop";
        shareDiskLaunchers(data);
        QCOMPARE(QFileInfo(link).symLinkTarget(), exports + "/applications/org.example.One.desktop");
        QVERIFY(QFileInfo::exists(data + "/icons/hicolor/scalable/apps/org.example.One.svg"));
        QVERIFY(QFileInfo::exists(data + "/dbus-1/services/org.example.One.service"));
        QVERIFY(!QFileInfo(data + "/applications/mimeinfo.cache").isSymLink());
        QVERIFY(!QFileInfo(data + "/applications/org.example.Mine.desktop").isSymLink());
        // without its disk the links stay, broken, for when it is back
        mounted(false);
        QVERIFY(QDir(at()).removeRecursively());
        shareDiskLaunchers(data);
        QVERIFY(QFileInfo(link).isSymLink());
        // the app was removed
        mounted(true);
        QDir().mkpath(exports + "/applications");
        shareDiskLaunchers(data);
        QVERIFY(!QFileInfo(link).isSymLink());
        QVERIFY(QFileInfo::exists(data + "/applications/org.example.Mine.desktop"));
    }
};

QTEST_GUILESS_MAIN(TstDiskList)
#include "tst_disklist.moc"
