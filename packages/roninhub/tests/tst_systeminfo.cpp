#include <QtTest>

#include <QElapsedTimer>
#include <QTemporaryDir>

#include "fakes.h"
#include "systeminfo.h"

// The "About this System" page's facts, from what real PCs answer (tests/fixtures/machines; the Hyprland
// text is `Hyprland --version` of the RoninOS package 0.57.2, the same text `hyprctl version` gives).
class TstSystemInfo : public QObject
{
    Q_OBJECT
    static QString file(const QString &path)
    {
        QFile f(QStringLiteral(FIXTURES "/") + path);
        if (!f.open(QIODevice::ReadOnly))
            qWarning("missing fixture %s", qPrintable(path));
        return QString::fromUtf8(f.readAll());
    }
    static SystemReading machine(const QString &name)
    {
        const QString d = QStringLiteral("machines/") + name + QLatin1Char('/');
        SystemReading r;
        r.osRelease = file(QStringLiteral("os/roninos-os-release"));
        r.kernel = QStringLiteral("7.4.0-roninos");
        r.hyprctl = file(QStringLiteral("hyprland/version.txt"));
        r.waylandDisplay = QStringLiteral("wayland-1");
        r.cpuinfo = file(d + "cpuinfo");
        r.meminfo = file(d + "meminfo");
        r.lspci = file(d + "lspci");
        r.vendor = file(d + "sys_vendor");
        r.product = file(d + "product_name");
        r.productVersion = file(d + "product_version");
        return r;
    }
    static QVariantMap row(const QVariantList &rows, const QString &name)
    {
        for (const QVariant &v : rows)
            if (v.toMap().value("name") == name)
                return v.toMap();
        return {};
    }
    static QString value(const QVariantList &rows, const QString &name) { return row(rows, name).value("value").toString(); }
    static QStringList names(const QVariantList &rows)
    {
        QStringList out;
        for (const QVariant &v : rows)
            out << v.toMap().value("name").toString();
        return out;
    }

private slots:
    // only what the owner listed, in that order
    void the_rows_and_their_order()
    {
        const SystemReading r = machine("msi-desktop");
        QCOMPARE(names(softwareRows(r)), QStringList({"RoninOS version", "Kernel version", "Hyprland version", "Graphics platform"}));
        QCOMPARE(names(hardwareRows(r)), QStringList({"Processor", "RAM", "GPU", "Manufacturer", "Product name", "System version"}));
    }

    void software_of_a_running_desktop()
    {
        const QVariantList rows = softwareRows(machine("msi-desktop"));
        QCOMPARE(value(rows, "RoninOS version"), QStringLiteral("0.1 (experimental)"));
        QCOMPARE(value(rows, "Kernel version"), QStringLiteral("7.4.0-roninos"));
        QCOMPARE(value(rows, "Hyprland version"), QStringLiteral("0.57.2"));
        QCOMPARE(value(rows, "Graphics platform"), QStringLiteral("Wayland"));
    }

    void hyprland_that_does_not_answer_shows_the_installed_version()
    {
        SystemReading r = machine("msi-desktop");
        r.hyprland = r.hyprctl;
        r.hyprctl = QStringLiteral("HYPRLAND_INSTANCE_SIGNATURE not set! (is hyprland running?)\n");
        QCOMPARE(value(softwareRows(r), "Hyprland version"), QStringLiteral("0.57.2 (not running)"));
        r.hyprctl.clear();
        r.hyprland.clear();
        QCOMPARE(value(softwareRows(r), "Hyprland version"), QStringLiteral("Not available"));
        QVERIFY(!row(softwareRows(r), "Hyprland version").value("known").toBool());
    }

    void graphics_platform_data()
    {
        QTest::addColumn<QString>("wayland");
        QTest::addColumn<QString>("type");
        QTest::addColumn<QString>("x");
        QTest::addColumn<QString>("shown");
        QTest::newRow("Hyprland with XWayland") << "wayland-1" << "wayland" << ":0" << "Wayland";
        QTest::newRow("Hyprland started from a console") << "wayland-1" << "tty" << ":0" << "Wayland";
        QTest::newRow("session type only") << "" << "wayland" << "" << "Wayland";
        QTest::newRow("X11 session") << "" << "x11" << ":0" << "X11";
        QTest::newRow("display only") << "" << "" << ":0" << "X11";
        QTest::newRow("neither") << "" << "tty" << "" << "Not available";
    }
    void graphics_platform()
    {
        QFETCH(QString, wayland);
        QFETCH(QString, type);
        QFETCH(QString, x);
        QFETCH(QString, shown);
        SystemReading r;
        r.waylandDisplay = wayland;
        r.sessionType = type;
        r.display = x;
        QCOMPARE(value(softwareRows(r), "Graphics platform"), shown);
    }

    void hardware_of_real_machines_data()
    {
        QTest::addColumn<QString>("name");
        QTest::addColumn<QStringList>("shown");  // in the order of the rows
        const QString no = QStringLiteral("Not available");
        QTest::newRow("branded board") << "msi-desktop"
            << QStringList{"Intel Core i9-9900K", "32 GB", "GeForce RTX 3080", "Micro-Star International", "MS-7B17", "1.0"};
        QTest::newRow("built at home, filler texts") << "custom-build"
            << QStringList{"AMD Ryzen 7 5800X", "64 GB", "AMD Radeon RX 6800/6800 XT / 6900 XT", no, no, no};
        QTest::newRow("laptop with two GPUs") << "laptop-hybrid"
            << QStringList{"13th Gen Intel Core i7-13700H", "16 GB", "Intel Iris Xe Graphics\nGeForce RTX 3050 Mobile", "LENOVO", "21DC0044US",
                           "ThinkPad X1 Extreme Gen 5 with a very long marketing name that needs two lines"};
        QTest::newRow("virtual machine") << "qemu"
            << QStringList{"QEMU Virtual CPU version 2.5+", "4 GB", "Red Hat, Inc. Virtio 1.0 GPU", "QEMU", "Standard PC (Q35 + ICH9, 2009)", "pc-q35-10.0"};
        // memory shared with the GPU matches no size sold; a card the id list doesn't name
        QTest::newRow("handheld") << "handheld"
            << QStringList{"AMD Custom APU 0405", "14.5 GB", "AMD graphics card", "Valve", "Jupiter", "1"};
    }
    void hardware_of_real_machines()
    {
        QFETCH(QString, name);
        QFETCH(QStringList, shown);
        QStringList got;
        for (const QVariant &v : hardwareRows(machine(name))) {
            const QVariantMap m = v.toMap();
            got << m.value("value").toString();
            QCOMPARE(m.value("known").toBool(), m.value("value").toString() != QLatin1String("Not available"));
        }
        QCOMPARE(got, shown);
    }

    void nothing_readable_is_not_available_everywhere()
    {
        QCOMPARE(softwareRows({}).size() + hardwareRows({}).size(), 10);
        for (const QVariantList &rows : {softwareRows({}), hardwareRows({})})
            for (const QVariant &v : rows)
                QCOMPARE(v.toMap().value("value").toString(), QStringLiteral("Not available"));
    }

    void filler_texts_data()
    {
        QTest::addColumn<QString>("text");
        QTest::addColumn<bool>("filler");
        for (const char *t : {"To be filled by O.E.M.", "TO BE FILLED BY O.E.M.", "System manufacturer", "System Version", "Default string", "Not Applicable",
                              "Not Specified", "None", "N/A", "Unknown", "INVALID", "O.E.M.", "x.x", "  ", "...", "0", "00000000"})
            QTest::newRow(t) << t << true;
        for (const char *t : {"1.0", "1", "ASUS", "None of the above", "System76", "HP"})
            QTest::newRow(t) << t << false;
    }
    void filler_texts()
    {
        QFETCH(QString, text);
        QFETCH(bool, filler);
        SystemReading r;
        r.product = text;
        const QVariantMap product = row(hardwareRows(r), "Product name");
        QVERIFY(product.contains("known"));
        QCOMPARE(product.value("known").toBool(), !filler);
    }

    // Reading takes a while on some PCs (lspci, a Hyprland that hangs): the window keeps going.
    void reading_never_holds_the_window()
    {
        const QThread *window = QThread::currentThread();
        std::atomic<const QThread *> reader = nullptr;
        SystemInfo info([&reader] {
            reader = QThread::currentThread();
            QThread::msleep(400);
            SystemReading r;
            r.kernel = QStringLiteral("7.4.0");
            return r;
        });
        QCOMPARE(names(info.software()).size(), 4);  // the rows are there, empty, so nothing jumps
        QCOMPARE(value(info.software(), "Kernel version"), QString());
        QSignalSpy changed(&info, &SystemInfo::changed);
        QElapsedTimer t;
        t.start();
        info.refresh();
        info.refresh();  // a second visit while it reads starts nothing new
        QVERIFY2(t.elapsed() < 200, qPrintable(QString::number(t.elapsed())));
        QTRY_COMPARE(changed.size(), 1);
        QVERIFY(reader.load() && reader.load() != window);
        QCOMPARE(value(info.software(), "Kernel version"), QStringLiteral("7.4.0"));
        QTest::qWait(600);
        QCOMPARE(changed.size(), 1);
    }

    // The real reader, over files and programs put in place of the PC's own.
    void the_reader_takes_everything_from_this_pc()
    {
        QTemporaryDir bin;
        const auto program = [&bin](const char *name, const QByteArray &body) {
            QFile f(bin.filePath(QString::fromLatin1(name)));
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write("#!/bin/sh\n" + body);
            f.close();
            f.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        };
        const QByteArray path = qgetenv("PATH");
        qputenv("PATH", bin.path().toUtf8() + ":" + path);
        qputenv("RONINHUB_DMI", FIXTURES "/machines/msi-desktop");
        qputenv("RONINHUB_CPUINFO", FIXTURES "/machines/msi-desktop/cpuinfo");
        qputenv("RONINHUB_MEMINFO", FIXTURES "/machines/msi-desktop/meminfo");
        qputenv("RONINHUB_OS_RELEASE", FIXTURES "/os/roninos-os-release");
        FakeMachine pc;
        pc.lspciText = file("machines/msi-desktop/lspci");

        // running
        program("hyprctl", "[ \"$1\" = version ] && cat " FIXTURES "/hyprland/version.txt\n");
        program("Hyprland", "exit 1\n");
        SystemReading r = readSystem(&pc);
        QCOMPARE(value(softwareRows(r), "RoninOS version"), QStringLiteral("0.1 (experimental)"));
        QCOMPARE(value(softwareRows(r), "Kernel version"), QSysInfo::kernelVersion());
        QCOMPARE(value(softwareRows(r), "Hyprland version"), QStringLiteral("0.57.2"));
        QCOMPARE(value(hardwareRows(r), "GPU"), QStringLiteral("GeForce RTX 3080"));
        QCOMPARE(value(hardwareRows(r), "Processor"), QStringLiteral("Intel Core i9-9900K"));
        QCOMPARE(value(hardwareRows(r), "Manufacturer"), QStringLiteral("Micro-Star International"));

        // hung: given up on in a moment, and the installed version shows
        program("hyprctl", "exec sleep 30\n");
        program("Hyprland", "[ \"$1\" = --version ] && cat " FIXTURES "/hyprland/version.txt\n");
        QElapsedTimer t;
        t.start();
        r = readSystem(&pc);
        QVERIFY2(t.elapsed() < 6000, qPrintable(QString::number(t.elapsed())));
        QCOMPARE(value(softwareRows(r), "Hyprland version"), QStringLiteral("0.57.2 (not running)"));

        qputenv("PATH", path);
        for (const char *v : {"RONINHUB_DMI", "RONINHUB_CPUINFO", "RONINHUB_MEMINFO", "RONINHUB_OS_RELEASE"})
            qunsetenv(v);
    }
};

QTEST_GUILESS_MAIN(TstSystemInfo)
#include "tst_systeminfo.moc"
