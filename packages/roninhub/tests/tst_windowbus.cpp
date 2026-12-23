#include <QFile>
#include <QTemporaryDir>
#include <QTest>
#include <QWindow>

#include "windowbus.h"

// `roninhub --page X` while RoninHub is open. Hyprland tells every window it is maximized, floating
// ones too, and takes a request to leave that as a request to switch: showing a window already on
// screen again must not ask for any size.
class TstWindowBus : public QObject
{
    Q_OBJECT
    QWindow window;
    QList<Qt::WindowState> asked;
    QTemporaryDir dir;

    // What the hyprctl on the PATH was asked, one argument per line; nothing when it wasn't.
    QString hyprctl() const
    {
        QFile f(dir.filePath("asked"));
        return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
    }

private slots:
    void initTestCase()
    {
        connect(&window, &QWindow::windowStateChanged, this, [this](Qt::WindowState s) { asked << s; });
        QFile fake(dir.filePath("hyprctl"));
        QVERIFY(fake.open(QIODevice::WriteOnly));
        fake.write("#!/bin/sh\nprintf '%s\\n' \"$@\" > '" + dir.filePath("asked").toUtf8() + "'\n");
        fake.close();
        QVERIFY(fake.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        qputenv("PATH", dir.path().toUtf8() + ':' + qgetenv("PATH"));
    }
    void init()
    {
        qunsetenv("HYPRLAND_INSTANCE_SIGNATURE");
        QFile::remove(dir.filePath("asked"));
        window.setProperty("page", "discover");
        window.hide();
        window.setWindowStates(Qt::WindowNoState);
    }
    void a_page_leaves_the_size_as_it_is_data()
    {
        QTest::addColumn<int>("state");
        QTest::newRow("maximized") << int(Qt::WindowMaximized);
        QTest::newRow("full screen") << int(Qt::WindowFullScreen);
        QTest::newRow("floating") << int(Qt::WindowNoState);
    }
    void a_page_leaves_the_size_as_it_is()
    {
        QFETCH(int, state);
        window.setWindowStates(Qt::WindowState(state));
        window.setVisible(true);
        asked.clear();
        WindowBus bus(&window);
        for (const char *page : {"about", "disks"}) {
            bus.Show(QString::fromLatin1(page), {});
            QCOMPARE(bus.page(), QString::fromLatin1(page));
            QCOMPARE(int(window.windowStates()), state);
        }
        QVERIFY(asked.isEmpty());
        QVERIFY(window.isVisible());
    }
    void a_page_brings_back_a_minimized_window_data()
    {
        QTest::addColumn<int>("before");
        QTest::newRow("maximized") << int(Qt::WindowMaximized);
        QTest::newRow("floating") << int(Qt::WindowNoState);
    }
    void a_page_brings_back_a_minimized_window()
    {
        QFETCH(int, before);
        window.setVisible(true);
        window.setWindowStates(Qt::WindowState(before) | Qt::WindowMinimized);
        WindowBus bus(&window);
        bus.Show(QStringLiteral("about"), {});
        QCOMPARE(int(window.windowStates()), before);
        QVERIFY(window.isVisible());
    }
    void a_page_shows_a_hidden_window()
    {
        WindowBus bus(&window);
        bus.Show(QStringLiteral("about"), {});
        QVERIFY(window.isVisible());
    }
    // Hyprland lets no app take the focus by itself (misc:focus_on_activate is off), and RoninOS
    // keeps minimized windows on a hidden workspace: only a focus asked of Hyprland brings one back.
    // The focus alone leaves a floating window behind the others (VM, 22 Dec).
    void hyprland_brings_the_window_to_the_front()
    {
        qputenv("HYPRLAND_INSTANCE_SIGNATURE", "test");
        WindowBus bus(&window);
        bus.Show(QStringLiteral("about"), {});
        QTRY_COMPARE(hyprctl(), QStringLiteral("--batch\ndispatch hl.dsp.focus({ window = \"class:org.roninos.Hub\" }) ; "
                                               "dispatch hl.dsp.window.alter_zorder({ mode = \"top\", window = \"class:org.roninos.Hub\" })\n"));
    }
    // It can have the focus and still be behind. Asking for the focus again would move the mouse.
    void a_window_with_the_focus_is_only_raised()
    {
        window.setVisible(true);
        window.requestActivate();
        QTRY_VERIFY(window.isActive());
        qputenv("HYPRLAND_INSTANCE_SIGNATURE", "test");
        WindowBus bus(&window);
        bus.Show(QStringLiteral("about"), {});
        QTRY_COMPARE(hyprctl(), QStringLiteral("--batch\ndispatch hl.dsp.window.alter_zorder({ mode = \"top\", window = \"class:org.roninos.Hub\" })\n"));
    }
    // Owner, 23 Dec: a .deb opened while RoninHub was open made a second window.
    void a_file_goes_to_the_window_already_open()
    {
        window.setVisible(true);
        window.setWindowStates(Qt::WindowMaximized | Qt::WindowMinimized);
        WindowBus bus(&window);
        QStringList opened;
        connect(&bus, &WindowBus::fileOpened, this, [&](const QString &path) { opened << path; });
        bus.OpenFile(QStringLiteral("/tmp/Downloads/a b.deb"), {});
        QCOMPARE(opened, QStringList{"/tmp/Downloads/a b.deb"});
        QCOMPARE(bus.page(), QStringLiteral("file"));
        QCOMPARE(int(window.windowStates()), int(Qt::WindowMaximized));   // back from minimized
        // never a page a launch may ask for: there is nothing to show without a file
        bus.Show(QStringLiteral("about"), {});
        bus.setPage(QStringLiteral("file"));
        QCOMPARE(bus.page(), QStringLiteral("about"));
        // nor anything but a file's full path
        bus.OpenFile(QStringLiteral("relative.deb"), {});
        QCOMPARE(opened.size(), 1);
        QCOMPARE(bus.page(), QStringLiteral("about"));
    }
    void other_desktops_are_not_asked()
    {
        WindowBus bus(&window);
        bus.Show(QStringLiteral("about"), {});
        QTest::qWait(300);
        QCOMPARE(hyprctl(), QString());
    }
};
QTEST_MAIN(TstWindowBus)
#include "tst_windowbus.moc"
