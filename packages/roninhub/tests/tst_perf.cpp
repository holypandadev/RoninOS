#include <QQmlApplicationEngine>
#include <QQuickWindow>
#include <QtQml/qqmlextensionplugin.h>
#include <QtTest>
#include <sys/resource.h>

#include "fakes.h"
#include "hub.h"
#include "register.h"

Q_IMPORT_QML_PLUGIN(RoninHubPlugin)

// Targets from the plan: under 200 MB with a 3000-app catalogue, about 0% CPU when idle.
static qint64 rssKb()
{
    QFile f("/proc/self/status");
    if (!f.open(QIODevice::ReadOnly))
        return -1;
    for (const QByteArray &line : f.readAll().split('\n'))
        if (line.startsWith("VmRSS:"))
            return line.mid(6).trimmed().split(' ').value(0).toLongLong();
    return -1;
}

static double cpuSeconds()
{
    rusage u{};
    getrusage(RUSAGE_SELF, &u);
    return u.ru_utime.tv_sec + u.ru_utime.tv_usec / 1e6 + u.ru_stime.tv_sec + u.ru_stime.tv_usec / 1e6;
}

class TstPerf : public QObject
{
    Q_OBJECT
    QTemporaryDir tmp;
private slots:
    void big_catalogue_stays_light_and_idle_is_quiet()
    {
        QDir().mkpath(tmp.path() + "/xml");
        QFile f(tmp.path() + "/xml/big.xml");
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("<?xml version=\"1.0\"?>\n<components version=\"1.0\" origin=\"flathub\">\n");
        const char *cats[] = {"Game", "Graphics", "Development", "Office", "Chat", "AudioVideo", "Utility"};
        for (int i = 0; i < 3000; ++i)
            f.write(QStringLiteral("<component type=\"desktop-application\"><id>org.example.App%1</id><name>App %1</name>"
                                   "<summary>Example application number %1 for testing</summary>"
                                   "<description><p>A longer description of example application %1, about two lines of text.</p></description>"
                                   "<categories><category>%2</category></categories>"
                                   "<bundle type=\"flatpak\">app/org.example.App%1/x86_64/stable</bundle>"
                                   "<releases><release version=\"1.%1\"/></releases></component>\n")
                        .arg(i).arg(QLatin1String(cats[i % 7])).toUtf8());
        f.write("</components>\n");
        f.close();

        const QString dir = tmp.path();
        Hub hub(new FakeFlatpak, new FakeDebs, [dir](Catalog &c) { return c.load({dir}, {}); });
        registerHub(&hub);
        QQmlApplicationEngine engine;
        engine.loadFromModule("RoninHub", "Main");
        QVERIFY(!engine.rootObjects().isEmpty());
        hub.load();
        QCOMPARE(hub.catalog().apps().size(), 3000);
        QTest::qWait(1500);

        const qint64 rss = rssKb();
        qInfo("RSS with 3000 apps: %lld MB", rss / 1024);
        QVERIFY2(rss > 0 && rss < 200 * 1024, qPrintable(QString::number(rss / 1024) + " MB"));

        const double before = cpuSeconds();
        QTest::qWait(5000);
        const double used = cpuSeconds() - before;
        qInfo("CPU while idle: %.1f%%", used / 5.0 * 100);
        QVERIFY2(used / 5.0 < 0.01, qPrintable(QString::number(used / 5.0 * 100) + "%"));
    }
};

QTEST_MAIN(TstPerf)
#include "tst_perf.moc"
