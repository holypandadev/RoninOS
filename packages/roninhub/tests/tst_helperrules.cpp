#include <QtTest>

#include "dpkgstatus.h"
#include "rules.h"

static QString fixture(const QString &name)
{
    QFile f(QStringLiteral(FIXTURES "/apt/") + name);
    if (!f.open(QIODevice::ReadOnly))
        return {};
    return QString::fromUtf8(f.readAll());
}

class TstHelperRules : public QObject
{
    Q_OBJECT
    const QSet<QString> important{QStringLiteral("coreutils"), QStringLiteral("apt")};
private slots:
    void rejects_hostile_names()
    {
        for (const QString &n : {QStringLiteral("-o=APT::x"), QStringLiteral("foo;rm"), QStringLiteral("../x"), QStringLiteral("Foo"),
                                 QStringLiteral(""), QString(300, QLatin1Char('a')), QStringLiteral("foo bar"), QStringLiteral("foo\nbar"),
                                 QStringLiteral("foo/bar"), QStringLiteral("foo=1.0")})
            QVERIFY2(!validPackageName(n), qPrintable(n));
    }
    void accepts_debian_names()
    {
        for (const QString &n : {QStringLiteral("g++"), QStringLiteral("libqt6core6t64"), QStringLiteral("localsend"), QStringLiteral("0ad"),
                                 QStringLiteral("python3.13")})
            QVERIFY2(validPackageName(n), qPrintable(n));
    }
    void refuses_removal_that_drags_the_desktop()
    {
        const auto v = checkRemoval(fixture("remove-drags-desktop.txt"), protectedPackages(), important);
        QVERIFY(!v.allowed);
        QCOMPARE(v.message, QStringLiteral("Removing this would also remove parts of RoninOS."));
    }
    void refuses_kernel_and_important()
    {
        QVERIFY(!checkRemoval(fixture("remove-kernel.txt"), protectedPackages(), important).allowed);
        QVERIFY(!checkRemoval(fixture("remove-important.txt"), protectedPackages(), important).allowed);
    }
    void allows_plain_app_removal()
    {
        const auto v = checkRemoval(fixture("remove-plain.txt"), protectedPackages(), important);
        QVERIFY(v.allowed);
    }
    void removal_of_nothing_is_not_allowed()
    {
        QVERIFY(!checkRemoval(fixture("remove-nothing.txt"), protectedPackages(), important).allowed);
    }
    void protected_list_names_the_system()
    {
        for (const char *p : {"roninos-desktop", "roninde", "roninhub", "roninos-branding", "roninos-archive-keyring", "systemd", "apt", "dpkg"})
            QVERIFY(protectedPackages().contains(QLatin1String(p)));
    }
    void important_packages_come_from_dpkg_status()
    {
        QCOMPARE(importantInstalledPackages(FIXTURES "/dpkg/status"), (QSet<QString>{"coreutils", "apt"}));
    }
    void install_never_removes_packages()
    {
        // A catalogue package that conflicts with a system package must fail, not take it away.
        QCOMPARE(aptInstallArgs("helium"), (QStringList{"-y", "install", "--no-remove", "--", "helium"}));
    }
    void job_ids_are_unique_across_helper_restarts()
    {
        // The helper exits when idle; a new one must not hand out "1" again.
        QVERIFY(jobId("aaaa", 1) != jobId("bbbb", 1));
        QVERIFY(jobId("aaaa", 1) != jobId("aaaa", 2));
        QVERIFY(helperInstance().size() >= 8);
        QCOMPARE(helperInstance(), helperInstance());
    }
    void upgrade_stamp_changes_only_with_lists_or_status()
    {
        QTemporaryDir d;
        QDir().mkpath(d.path() + "/lists");
        QFile s(d.path() + "/status");
        QVERIFY(s.open(QIODevice::WriteOnly));
        s.write("x");
        s.close();
        const QString a = upgradesStamp(d.path() + "/lists", d.path() + "/status");
        QCOMPARE(upgradesStamp(d.path() + "/lists", d.path() + "/status"), a);
        QVERIFY(s.open(QIODevice::ReadWrite));
        QVERIFY(s.setFileTime(QDateTime::currentDateTime().addSecs(60), QFileDevice::FileModificationTime));
        s.close();
        QVERIFY(upgradesStamp(d.path() + "/lists", d.path() + "/status") != a);
    }
    void parses_download_and_install_status()
    {
        auto d = parseAptStatus("dlstatus:1:40.0:Retrieving file 1 of 3", AptMode::Install);
        QVERIFY(d);
        QCOMPARE(d->percent, 20);
        QCOMPARE(d->phase, QStringLiteral("Downloading"));
        auto i = parseAptStatus("pmstatus:helium:60.0:Installing helium (amd64)", AptMode::Install);
        QVERIFY(i);
        QCOMPARE(i->percent, 80);
        QCOMPARE(i->phase, QStringLiteral("Installing"));
        auto r = parseAptStatus("pmstatus:helium:50.0:Removing helium (amd64)", AptMode::Remove);
        QCOMPARE(r->percent, 50);
        QCOMPARE(r->phase, QStringLiteral("Removing"));
        auto only = parseAptStatus("dlstatus:2:40.0:Retrieving file 2 of 3", AptMode::DownloadOnly);
        QCOMPARE(only->percent, 40);
        QVERIFY(!parseAptStatus("garbage", AptMode::Install));
        QVERIFY(!parseAptStatus("pmstatus:x:notanumber:y", AptMode::Install));
    }
};

QTEST_GUILESS_MAIN(TstHelperRules)
#include "tst_helperrules.moc"
