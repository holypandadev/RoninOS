#include <QDir>
#include <QFile>
#include <QTemporaryDir>
#include <QSignalSpy>
#include <QTest>

#include "desktopentries.h"
#include "fakes.h"
#include "pcsettings.h"

namespace {
QString readText(const QString &path)
{
    QFile f(path);
    f.open(QIODevice::ReadOnly);
    return QString::fromUtf8(f.readAll());
}
void writeText(const QString &path, const QString &text)
{
    QDir().mkpath(QFileInfo(path).absolutePath());
    QFile f(path);
    f.open(QIODevice::WriteOnly | QIODevice::Truncate);
    f.write(text.toUtf8());
}
QString execOf(const QString &desktopFile)
{
    for (const QString &line : readText(desktopFile).split('\n'))
        if (line.startsWith("Exec="))
            return line.mid(5);
    return {};
}
}

class TestPcSettings : public QObject
{
    Q_OBJECT
    QTemporaryDir home;
    FakeCommands cmd;
    QStringList dataDirs() const { return {QStringLiteral(FIXTURES)}; }  // FIXTURES/applications
    QString autostart(const QString &id) const { return home.path() + "/.config/autostart/" + id + ".desktop"; }
    QVariantMap startupEntry(PcSettings &s, const QString &id)
    {
        for (const QVariant &v : s.startupApps())
            if (v.toMap().value("id") == id)
                return v.toMap();
        return {};
    }

    QVariantMap defaultFor(PcSettings &s, const QString &category)
    {
        for (const QVariant &v : s.defaultApps())
            if (v.toMap().value("category") == category)
                return v.toMap();
        return {};
    }

private slots:
    // Review, 23 Dec: an app installed after RoninHub was opened was not offered as a default app, nor
    // to open at start, until RoninHub was opened again; nor was a lock time changed in Dux Shell seen.
    void refresh_sees_what_changed_outside()
    {
        QTemporaryDir data;
        PcSettings s(&cmd, home.path(), {data.path()});
        QSignalSpy changed(&s, &PcSettings::changed);
        s.refresh();
        QCOMPARE(changed.size(), 1);
        s.refresh();
        QCOMPARE(changed.size(), 1);   // nothing changed: the page is not drawn again
        writeText(data.path() + "/applications/new.browser.desktop",
                  "[Desktop Entry]\nType=Application\nName=New Browser\nExec=new\nMimeType=x-scheme-handler/http;\n");
        s.refresh();
        QCOMPARE(changed.size(), 2);
        QCOMPARE(s.installed().size(), 1);
        writeText(home.path() + "/.config/dms/settings.json", "{\"acLockTimeout\": 600}");
        s.refresh();
        QCOMPARE(changed.size(), 3);
        QCOMPARE(s.lockMinutes(), 10);
        QVERIFY(QFile::remove(home.path() + "/.config/dms/settings.json"));
    }

    void notify_off_disables_the_update_widget()
    {
        QDir().mkpath(home.path() + "/.config/dms");
        QFile::copy(FIXTURES "/dms/settings.json", home.path() + "/.config/dms/settings.json");
        QFile(home.path() + "/.config/dms/settings.json").setPermissions(QFile::ReadOwner | QFile::WriteOwner);
        PcSettings s(&cmd, home.path(), dataDirs());
        QVERIFY(s.notifyUpdates());
        s.setNotifyUpdates(false);
        QVERIFY(!s.notifyUpdates());
        const QString text = readText(home.path() + "/.config/dms/settings.json");
        QVERIFY(text.contains("\"systemTray\""));  // the other widgets stay
        PcSettings again(&cmd, home.path(), dataDirs());
        QVERIFY(!again.notifyUpdates());
    }

    void lock_time_sets_the_dms_key()
    {
        PcSettings s(&cmd, home.path(), dataDirs());
        QCOMPARE(s.lockMinutes(), 0);
        s.setLockMinutes(10);
        QCOMPARE(s.lockMinutes(), 10);
        QVERIFY(readText(home.path() + "/.config/dms/settings.json").contains("\"acLockTimeout\": 600"));
        QVERIFY(readText(home.path() + "/.config/dms/settings.json").contains("\"batteryLockTimeout\": 600"));
        s.setLockMinutes(7);  // not one of the choices
        QCOMPARE(s.lockMinutes(), 10);
    }

    void broken_settings_file_is_left_alone()
    {
        const QString path = home.path() + "/.config/dms/settings.json";
        QDir().mkpath(home.path() + "/.config/dms");
        QFile f(path);
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        f.write("{ \"acLockTimeout\": 0, ");
        f.close();
        PcSettings s(&cmd, home.path(), dataDirs());
        QSignalSpy failed(&s, &PcSettings::failed);
        s.setLockMinutes(10);
        s.setNotifyUpdates(false);
        QCOMPARE(readText(path), QString("{ \"acLockTimeout\": 0, "));
        QCOMPARE(failed.count(), 2);
    }

    void system_settings_opens_dms_settings()
    {
        PcSettings s(&cmd, home.path(), dataDirs());
        s.openSystemSettings();
        QVERIFY(cmd.calls.contains("dms ipc call settings open"));
    }

    void autologin_reads_greetd_and_asks_the_helper()
    {
        QTemporaryDir etc;
        writeText(etc.path() + "/config.toml", "[default_session]\ncommand = \"greeter\"\nuser = \"_greetd\"\n\n"
                                               "[initial_session]\ncommand = \"/usr/bin/roninos-session\"\nuser = \"ana\"\n");
        FakeDebs debs;
        PcSettings s(&cmd, home.path(), dataDirs());
        s.setGreetdConfig(etc.path() + "/config.toml", "ana");
        s.setDebs(&debs);
        QVERIFY(s.autologin());
        s.setGreetdConfig(etc.path() + "/config.toml", "ben");
        QVERIFY(!s.autologin());
        QSignalSpy changed(&s, &PcSettings::changed);
        s.setAutologin(true);
        QCOMPARE(debs.calls, QStringList{"autologin on"});
        debs.jobs.last()->finish(true);
        QTRY_VERIFY(changed.count() > 0);
    }

    void default_apps_list_nine_kinds_in_order()
    {
        PcSettings s(&cmd, home.path(), dataDirs());
        QStringList labels, categories;
        for (const QVariant &v : s.defaultApps()) {
            labels << v.toMap().value("label").toString();
            categories << v.toMap().value("category").toString();
        }
        QCOMPARE(labels, QStringList({"Web browser", "File explorer", "Terminal", "Text editor", "Document viewer",
                                      "Archive manager", "Videos", "Images", "Music"}));
        QCOMPARE(categories, QStringList({"browser", "files", "terminal", "text", "documents", "archives", "videos",
                                          "images", "music"}));
        QStringList editors;
        for (const QVariant &c : defaultFor(s, "text").value("candidates").toList())
            editors << c.toMap().value("id").toString();
        QCOMPARE(editors, QStringList({"org.gnome.TextEditor", "dev.zed.Zed"}));  // by name: Text Editor, Zed
        QStringList terminals;
        for (const QVariant &c : defaultFor(s, "terminal").value("candidates").toList())
            terminals << c.toMap().value("id").toString();
        QCOMPARE(terminals, QStringList({"com.mitchellh.ghostty", "org.gnome.Terminal"}));
    }

    // Audit 2026-12-12: a change that could not be written still said it was set.
    void a_change_that_cannot_be_saved_says_so()
    {
        PcSettings s(&cmd, QStringLiteral("/proc/roninhub-no-home"), dataDirs());  // not writable, not even by root
        QSignalSpy failed(&s, &PcSettings::failed);
        s.setDefaultApp("videos", "org.gnome.Showtime");
        QCOMPARE(failed.count(), 1);
        s.setDefaultApp("terminal", "com.mitchellh.ghostty");
        QCOMPARE(failed.count(), 2);
        s.addStartupApp("com.discordapp.Discord");
        QCOMPARE(failed.count(), 3);
        s.setLockMinutes(10);
        QCOMPARE(failed.count(), 4);
        QVERIFY(failed.first().first().toString().contains("couldn't be saved"));
    }
    void setting_videos_writes_every_video_type()
    {
        PcSettings s(&cmd, home.path(), dataDirs());
        s.setDefaultApp("videos", "org.gnome.Showtime");
        const QString list = readText(home.path() + "/.config/mimeapps.list");
        for (const QString type : {"video/mp4", "video/x-matroska", "video/webm", "video/quicktime"})
            QVERIFY2(list.contains(QString("\n%1=org.gnome.Showtime.desktop").arg(type)), qPrintable(list));
        QVERIFY(list.startsWith("[Default Applications]"));
        QCOMPARE(defaultFor(s, "videos").value("current").toString(), QStringLiteral("org.gnome.Showtime"));
    }

    void default_app_keeps_other_mime_entries()
    {
        const QString before = "[Added Associations]\nimage/png=gimp.desktop;\n\n[Default Applications]\n"
                               "application/x-custom=mine.desktop\ntext/plain=org.gnome.TextEditor.desktop\n";
        writeText(home.path() + "/.config/mimeapps.list", before);
        PcSettings s(&cmd, home.path(), dataDirs());
        s.setDefaultApp("text", "dev.zed.Zed");
        const QString after = readText(home.path() + "/.config/mimeapps.list");
        QVERIFY(after.contains("[Added Associations]\nimage/png=gimp.desktop;"));
        QVERIFY(after.contains("application/x-custom=mine.desktop"));
        QVERIFY(after.contains("text/plain=dev.zed.Zed.desktop"));
        QVERIFY(!after.contains("text/plain=org.gnome.TextEditor.desktop"));
        QCOMPARE(after.count("[Default Applications]"), 1);
    }

    void terminal_choice_goes_to_xdg_terminals_list()
    {
        PcSettings s(&cmd, home.path(), dataDirs());
        s.setDefaultApp("terminal", "com.mitchellh.ghostty");
        const QString list = readText(home.path() + "/.config/xdg-terminals.list");
        QCOMPARE(list.split('\n').first(), QStringLiteral("com.mitchellh.ghostty.desktop"));
        QCOMPARE(defaultFor(s, "terminal").value("current").toString(), QStringLiteral("com.mitchellh.ghostty"));
    }

    void current_falls_back_to_the_system_list()
    {
        QTemporaryDir etc;
        writeText(etc.path() + "/mimeapps.list", "[Default Applications]\ntext/plain=dev.zed.Zed.desktop\n");
        writeText(etc.path() + "/xdg-terminals.list", "# RoninOS\norg.gnome.Terminal.desktop\n");
        PcSettings s(&cmd, home.path(), dataDirs());
        s.setSystemConfigDirs({etc.path()});
        QCOMPARE(defaultFor(s, "text").value("current").toString(), QStringLiteral("dev.zed.Zed"));
        QCOMPARE(defaultFor(s, "terminal").value("current").toString(), QStringLiteral("org.gnome.Terminal"));
        QCOMPARE(defaultFor(s, "music").value("current").toString(), QString());
    }
    void init()
    {
        QDir(home.path()).removeRecursively();
        QDir().mkpath(home.path());
        cmd = FakeCommands{};
    }

    void icons_resolve_to_files()
    {
        QCOMPARE(iconFile("com.discordapp.Discord", dataDirs()), QStringLiteral(FIXTURES "/icons/hicolor/48x48/apps/com.discordapp.Discord.png"));
        QCOMPARE(iconFile("dev.zed.Zed", dataDirs()), QStringLiteral(FIXTURES "/icons/hicolor/scalable/apps/dev.zed.Zed.svg"));
        QCOMPARE(iconFile("no-such-icon", dataDirs()), QString());
        // Zed installs its icon only in the largest sizes (owner's PC, 23 Dec: a letter in its place)
        QTemporaryDir data;
        for (const char *size : {"1024x1024", "512x512"}) {
            const QString path = data.path() + "/icons/hicolor/" + size + "/apps/zed.png";
            writeText(path, "png");
            QCOMPARE(iconFile("zed", {data.path()}), path);
        }
        QCOMPARE(iconFile(FIXTURES "/icons/hicolor/scalable/apps/dev.zed.Zed.svg", {}), QStringLiteral(FIXTURES "/icons/hicolor/scalable/apps/dev.zed.Zed.svg"));
        PcSettings s(&cmd, home.path(), dataDirs());
        s.addStartupApp("com.discordapp.Discord");
        QVERIFY(s.startupApps().first().toMap().value("icon").toString().endsWith("/48x48/apps/com.discordapp.Discord.png"));
    }

    void installed_lists_visible_apps_by_name()
    {
        const QList<DesktopEntry> apps = installedApps(dataDirs());
        QStringList ids;
        for (const DesktopEntry &e : apps)
            ids << e.id;
        QVERIFY(ids.contains("com.discordapp.Discord"));
        QVERIFY(!ids.contains("hidden-helper"));
        PcSettings s(&cmd, home.path(), dataDirs());
        QStringList names;
        for (const QVariant &v : s.installed())
            names << v.toMap().value("name").toString();
        QStringList sorted = names;
        std::sort(sorted.begin(), sorted.end(), [](const QString &a, const QString &b) { return a.localeAwareCompare(b) < 0; });
        QCOMPARE(names, sorted);
        QVERIFY(names.contains("Discord"));
    }

    void adding_an_app_writes_an_autostart_entry()
    {
        PcSettings s(&cmd, home.path(), dataDirs());
        s.addStartupApp("com.discordapp.Discord");
        const QString file = autostart("com.discordapp.Discord");
        QVERIFY(QFile::exists(file));
        QVERIFY2(execOf(file).endsWith("com.discordapp.Discord --start-minimized"), qPrintable(execOf(file)));
        QVERIFY(!execOf(file).contains("%U"));
        QVERIFY(readText(file).contains("X-RoninHub=true"));
        const QVariantMap e = startupEntry(s, "com.discordapp.Discord");
        QCOMPARE(e.value("name").toString(), QStringLiteral("Discord"));
        QVERIFY(e.value("enabled").toBool());
        QVERIFY(e.value("hidden").toBool());
    }

    void apps_without_a_tray_option_open_their_window()
    {
        PcSettings s(&cmd, home.path(), dataDirs());
        s.addStartupApp("com.spotify.Client");
        QVERIFY(!startupEntry(s, "com.spotify.Client").value("hidden").toBool());
        QVERIFY2(execOf(autostart("com.spotify.Client")).endsWith("--file-forwarding com.spotify.Client"),
                 qPrintable(execOf(autostart("com.spotify.Client"))));
    }

    void switching_off_sets_hidden()
    {
        PcSettings s(&cmd, home.path(), dataDirs());
        s.addStartupApp("com.valvesoftware.Steam");
        s.setStartupEnabled("com.valvesoftware.Steam", false);
        QVERIFY(readText(autostart("com.valvesoftware.Steam")).contains("\nHidden=true"));
        QVERIFY(!startupEntry(s, "com.valvesoftware.Steam").value("enabled").toBool());
        s.setStartupEnabled("com.valvesoftware.Steam", true);
        QVERIFY(!readText(autostart("com.valvesoftware.Steam")).contains("Hidden="));
        QVERIFY(startupEntry(s, "com.valvesoftware.Steam").value("enabled").toBool());
    }

    void hand_made_autostart_entries_are_listed_and_kept()
    {
        const QString mine = "[Desktop Entry]\n# my own\nType=Application\nName=My script\nExec=/opt/my-scripts/sync.sh --quiet\n";
        writeText(autostart("my-sync"), mine);
        PcSettings s(&cmd, home.path(), dataDirs());
        QCOMPARE(startupEntry(s, "my-sync").value("name").toString(), QStringLiteral("My script"));
        s.setStartupEnabled("my-sync", false);
        const QString after = readText(autostart("my-sync"));
        QVERIFY(after.contains("Exec=/opt/my-scripts/sync.sh --quiet"));
        QVERIFY(after.contains("# my own"));
        QVERIFY(after.contains("Hidden=true"));
    }
};

QTEST_GUILESS_MAIN(TestPcSettings)
#include "tst_pcsettings.moc"
