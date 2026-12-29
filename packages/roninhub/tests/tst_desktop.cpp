#include <QSignalSpy>
#include <QElapsedTimer>
#include <QColor>
#include "commands.h"
#include <QDir>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QTemporaryDir>
#include <QTest>
#include <QUrl>

#include "desktopsettings.h"
#include <QColor>
#include <cmath>
#include <cstdio>
#include "fakes.h"

namespace {
QJsonObject readJson(const QString &path)
{
    QFile f(path);
    f.open(QIODevice::ReadOnly);
    return QJsonDocument::fromJson(f.readAll()).object();
}
QJsonObject element(const QJsonObject &settings, const QString &list, const QString &id)
{
    for (const QJsonValue &v : settings.value(list).toArray())
        if (v.toObject().value("id").toString() == id)
            return v.toObject();
    return {};
}
}

class TestDesktop : public QObject
{
    Q_OBJECT
    QTemporaryDir home;
    FakeCommands cmd;
    QString settingsPath() const { return home.path() + "/.config/dms/settings.json"; }
    QString sessionPath() const { return home.path() + "/.local/state/dms/session.json"; }
    QString userLua() const { return home.path() + "/.config/hypr/roninos/user.lua"; }
    static QString readText(const QString &path)
    {
        QFile f(path);
        f.open(QIODevice::ReadOnly);
        return QString::fromUtf8(f.readAll());
    }
    QString looks() const { return QStringLiteral(FIXTURES "/looks"); }
    QVariantMap look(DesktopSettings &d, const QString &id)
    {
        for (const QVariant &v : d.looks())
            if (v.toMap().value("id") == id)
                return v.toMap();
        return {};
    }

    QString themes() const { return QStringLiteral(SHIPPED_THEMES); }
    QVariantMap theme(DesktopSettings &d, const QString &id)
    {
        for (const QVariant &v : d.themes())
            if (v.toMap().value("id") == id)
                return v.toMap();
        return {};
    }
    static double luminance(const QString &hex)
    {
        const QColor c(hex);
        auto ch = [](double x) { return x <= 0.03928 ? x / 12.92 : std::pow((x + 0.055) / 1.055, 2.4); };
        return 0.2126 * ch(c.redF()) + 0.7152 * ch(c.greenF()) + 0.0722 * ch(c.blueF());
    }
    static double contrast(const QString &a, const QString &b)
    {
        const double la = luminance(a), lb = luminance(b);
        return (std::max(la, lb) + 0.05) / (std::min(la, lb) + 0.05);
    }

    // As the shell writes a file: a new one beside it, put in its place. RoninHub sees both steps.
    void shellWrites(const QString &path, const QByteArray &text)
    {
        QDir().mkpath(QFileInfo(path).path());
        QFile f(path + ".tmp");
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        f.write(text);
        f.close();
        QTest::qWait(60);   // the folder changed, the file did not yet
        QCOMPARE(::rename(QFile::encodeName(f.fileName()).constData(), QFile::encodeName(path).constData()), 0);
        QTest::qWait(60);
    }

private slots:
    void init()
    {
        qputenv("XDG_CURRENT_DESKTOP", "Hyprland");
        QDir(home.path()).removeRecursively();
        QDir().mkpath(home.path() + "/.config/dms");
        QFile::copy(FIXTURES "/dms/settings.json", settingsPath());
        QFile(settingsPath()).setPermissions(QFile::ReadOwner | QFile::WriteOwner);
        cmd = FakeCommands{};
    }


    // Colour themes: a folder each (theme.json, colors.json, screenshot.png), RoninOS's own first.
    void themes_come_from_the_theme_folders()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        d.setThemesDir(themes());
        QStringList names;
        for (const QVariant &v : d.themes())
            names << v.toMap().value("name").toString();
        QCOMPARE(names, QStringList({"RoninOS", "Void", "Adwaita", "Neon Dream", "Sky"}));
        // Our themes are our own: no card names where its colours came from.
        for (const QVariant &v : d.themes())
            QVERIFY(!v.toMap().contains("credit"));
        for (const QVariant &v : d.themes()) {
            const QString image = v.toMap().value("image").toString();
            QVERIFY2(QFile::exists(QUrl(image).toLocalFile()), qPrintable(v.toMap().value("id").toString() + " has no screenshot"));
        }
    }

    // In light mode each colour card shows that theme's light screenshot.
    void light_mode_shows_light_screenshots()
    {
        cmd.outputs.insert("dms ipc call theme getMode", "dark\n");
        DesktopSettings d(&cmd, looks(), home.path());
        d.setThemesDir(themes());
        for (const QVariant &v : d.themes())
            QVERIFY(v.toMap().value("image").toString().endsWith("/screenshot.png"));
        d.setMode("light");
        for (const QVariant &v : d.themes()) {
            const QString image = v.toMap().value("image").toString();
            QVERIFY2(image.endsWith("/screenshot-light.png"), qPrintable(v.toMap().value("id").toString() + ": " + image));
            QVERIFY2(QFile::exists(QUrl(image).toLocalFile()), qPrintable(image + " is missing"));
        }
    }

    // In light mode the themes differ in their background too, as they do in dark mode.
    void light_themes_have_their_own_backgrounds()
    {
        QMap<QString, QJsonObject> light;
        for (const QString &id : QDir(themes()).entryList(QDir::Dirs | QDir::NoDotAndDotDot))
            if (QFile::exists(themes() + "/" + id + "/colors.json"))
                light.insert(id, readJson(themes() + "/" + id + "/colors.json").value("light").toObject());
        QCOMPARE(light.size(), 4);
        for (auto a = light.cbegin(); a != light.cend(); ++a)
            for (auto b = std::next(a); b != light.cend(); ++b)
                for (const char *key : {"surface", "surfaceContainer"}) {
                    const QColor x(a.value().value(key).toString()), y(b.value().value(key).toString());
                    const int d = qAbs(x.red() - y.red()) + qAbs(x.green() - y.green()) + qAbs(x.blue() - y.blue());
                    QVERIFY2(d >= 24, qPrintable(QString("%1 and %2 share their light %3 (%4)").arg(a.key(), b.key(), key).arg(d)));
                }
    }

    // In light mode a theme's description says what it looks like in light mode.
    void light_mode_shows_light_descriptions()
    {
        cmd.outputs.insert("dms ipc call theme getMode", "dark\n");
        DesktopSettings d(&cmd, looks(), home.path());
        d.setThemesDir(themes());
        QVERIFY(theme(d, "void").value("summary").toString().contains("black"));
        d.setMode("light");
        QVERIFY(theme(d, "void").value("summary").toString().contains("white"));
        for (const QVariant &v : d.themes())
            QVERIFY2(!v.toMap().value("summary").toString().contains("black"), qPrintable(v.toMap().value("id").toString()));
    }

    void roninos_colours_are_current_on_a_fresh_install()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        d.setThemesDir(themes());
        QVERIFY(theme(d, "roninos").value("current").toBool());
        QVERIFY(!theme(d, "void").value("current").toBool());
    }

    // Audit 2026-12-12: a change that could not be written still said "applied".
    void a_change_that_cannot_be_saved_says_so()
    {
        const QString nowhere = QStringLiteral("/proc/roninhub-no-home");  // not writable, not even by root
        DesktopSettings d(&cmd, looks(), nowhere);
        d.setThemesDir(themes());
        QSignalSpy failed(&d, &DesktopSettings::failed);
        d.applyLook("classic");
        QCOMPARE(failed.count(), 1);
        d.applyTheme("sky");
        QCOMPARE(failed.count(), 2);
        d.setSeeThrough(false);
        QCOMPARE(failed.count(), 3);
        d.setDynamicTiling(true);
        QCOMPARE(failed.count(), 4);
        d.setSnapAssist(false);
        QCOMPARE(failed.count(), 5);
        QVERIFY(failed.first().first().toString().contains("couldn't be saved"));
    }
    // A theme only points Dux Shell at its colours: the look and everything else stay.
    void a_theme_points_dms_at_its_colours_and_keeps_the_look()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        d.setThemesDir(themes());
        d.applyLook("classic");
        const QJsonObject before = readJson(settingsPath());
        d.applyTheme("sky");
        QJsonObject s = readJson(settingsPath());
        QCOMPARE(s.value("currentThemeName").toString(), QStringLiteral("custom"));
        QCOMPARE(s.value("customThemeFile").toString(), themes() + "/sky/colors.json");
        QVERIFY(theme(d, "sky").value("current").toBool());
        QVERIFY(!theme(d, "roninos").value("current").toBool());
        QVERIFY(look(d, "classic").value("current").toBool());
        for (const QString &key : before.keys())
            if (key != "customThemeFile")
                QCOMPARE(s.value(key), before.value(key));
        d.applyTheme("roninos");
        s = readJson(settingsPath());
        QCOMPARE(s.value("customThemeFile").toString(), QStringLiteral("/usr/share/roninos/dms/roninos-theme.json"));
        QCOMPARE(s, before);
    }

    void reset_brings_back_roninos_colours()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        d.setThemesDir(themes());
        d.applyTheme("void");
        d.resetToDefault();
        QVERIFY(theme(d, "roninos").value("current").toBool());
    }

    void a_theme_leaves_a_broken_settings_file_alone()
    {
        QFile f(settingsPath());
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        f.write("{ broken");
        f.close();
        DesktopSettings d(&cmd, looks(), home.path());
        d.setThemesDir(themes());
        QSignalSpy failed(&d, &DesktopSettings::failed);
        d.applyTheme("sky");
        QCOMPARE(failed.count(), 1);
        QCOMPARE(readText(settingsPath()), QStringLiteral("{ broken"));
    }

    // Every shipped theme, dark and light: text at least 4.5:1 on what it sits on, the accent,
    // outline and status colours at least 3:1 on the surface (WCAG 2.1 AA).
    void shipped_themes_are_readable()
    {
        const QList<std::tuple<const char *, const char *, double>> pairs = {
            {"surfaceText", "surface", 4.5}, {"surfaceText", "surfaceContainer", 4.5}, {"surfaceText", "surfaceContainerHigh", 4.5},
            {"backgroundText", "background", 4.5}, {"surfaceVariantText", "surfaceVariant", 4.5},
            {"surfaceVariantText", "surfaceContainer", 4.5}, {"primaryText", "primary", 4.5},
            {"primary", "surface", 3}, {"primary", "surfaceContainer", 3}, {"outline", "surface", 3},
            {"error", "surface", 3}, {"warning", "surface", 3}, {"info", "surface", 3}};
        int checked = 0;
        for (const QString &id : QDir(themes()).entryList(QDir::Dirs | QDir::NoDotAndDotDot)) {
            if (!QFile::exists(themes() + "/" + id + "/colors.json"))
                continue;  // RoninOS's own colours ship with the desktop
            const QJsonObject t = readJson(themes() + "/" + id + "/colors.json");
            for (const char *mode : {"dark", "light"}) {
                const QJsonObject c = t.value(mode).toObject();
                for (const auto &[fg, bg, min] : pairs) {
                    const double r = contrast(c.value(fg).toString(), c.value(bg).toString());
                    QVERIFY2(r >= min, qPrintable(QString("%1 %2: %3 on %4 is %5").arg(id, mode, fg, bg).arg(r, 0, 'f', 2)));
                    ++checked;
                }
            }
        }
        QCOMPARE(checked, 4 * 2 * 13);
    }

    // Neon Dream is Cyberdream's green accent: green buttons and highlights, dark and light.
    void neon_dream_is_green()
    {
        const QJsonObject t = readJson(themes() + "/neon-dream/colors.json");
        for (const char *mode : {"dark", "light"}) {
            for (const char *key : {"primary", "surfaceTint", "primaryContainer"}) {
                const QColor c(t.value(mode).toObject().value(key).toString());
                QVERIFY2(c.hslHue() >= 90 && c.hslHue() <= 150, qPrintable(QString("%1 %2 hue %3").arg(mode, key).arg(c.hslHue())));
            }
        }
        QCOMPARE(t.value("dark").toObject().value("primary").toString(), QStringLiteral("#8efc7f"));
        DesktopSettings d(&cmd, looks(), home.path());
        d.setThemesDir(themes());
        QVERIFY(theme(d, "neon-dream").value("summary").toString().contains("green"));
    }

    // A look is a folder: look.json, screenshot.png and maybe hyprland.lua. By "order": the first is the default.
    void looks_come_from_the_look_folders()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        QStringList names;
        for (const QVariant &v : d.looks())
            names << v.toMap().value("name").toString();
        QCOMPARE(names, QStringList({"Ronin", "Sunset", "Whole", "Islands", "Classic", "Focus"}));
        QCOMPARE(look(d, "sunset").value("image").toString(), QUrl::fromLocalFile(looks() + "/sunset/screenshot.png").toString());
        QVERIFY(look(d, "islands").value("image").toString().isEmpty());
        QCOMPARE(d.looks().first().toMap().value("id").toString(), QStringLiteral("ronin"));
        QVERIFY(!look(d, "islands").value("summary").toString().isEmpty());
    }

    // In light mode each look card shows its light screenshot.
    void light_mode_shows_light_look_screenshots()
    {
        cmd.outputs.insert("dms ipc call theme getMode", "dark\n");
        DesktopSettings d(&cmd, QStringLiteral(SHIPPED_LOOKS), home.path());
        for (const QVariant &v : d.looks())
            QVERIFY(v.toMap().value("image").toString().endsWith("/screenshot.png"));
        d.setMode("light");
        QCOMPARE(d.looks().size(), 5);
        for (const QVariant &v : d.looks()) {
            const QString image = v.toMap().value("image").toString();
            QVERIFY2(image.endsWith("/screenshot-light.png"), qPrintable(v.toMap().value("id").toString() + ": " + image));
            QVERIFY2(QFile::exists(QUrl(image).toLocalFile()), qPrintable(image + " is missing"));
        }
    }

    // Owner 23 Dec: changing the look in RoninHub took his 80% opacity away.
    void no_shipped_look_changes_the_opacity_or_the_blur()
    {
        QJsonObject s = readJson(settingsPath());
        s.insert("popupTransparency", 0.8);
        s.insert("blurEnabled", true);
        s.insert("blurStrength", 48);
        QFile f(settingsPath());
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        f.write(QJsonDocument(s).toJson());
        f.close();
        DesktopSettings d(&cmd, QStringLiteral(SHIPPED_LOOKS), home.path());
        QCOMPARE(d.looks().size(), 5);
        QCOMPARE(d.looks().first().toMap().value("id").toString(), QStringLiteral("frame"));
        for (const QVariant &v : d.looks()) {
            const QString id = v.toMap().value("id").toString();
            d.applyLook(id);
            QVERIFY2(look(d, id).value("current").toBool(), qPrintable(id));
            const QJsonObject now = readJson(settingsPath());
            QCOMPARE(now.value("popupTransparency").toDouble(), 0.8);
            QCOMPARE(now.value("blurEnabled").toBool(), true);
            QCOMPARE(now.value("blurStrength").toInt(), 48);
        }
    }

    // 27 Dec: Dux Shell puts the bar's style it kept under the frame back at the next login: over the new look's,
    // and no look was the one in use any more. The settings RoninOS comes with have it kept already.
    void a_look_drops_the_bar_style_kept_from_the_one_before()
    {
        const QString kept = QStringLiteral("connectedFrameBarStyleBackups");
        QJsonObject fresh = readJson(settingsPath());
        QJsonObject styles = fresh.value(kept).toObject();
        QVERIFY(styles.contains("default"));
        const QJsonObject second{{"squareCorners", true}};   // of a second bar, which no look sets
        styles.insert("second", second);
        fresh.insert(kept, styles);
        DesktopSettings d(&cmd, QStringLiteral(SHIPPED_LOOKS), home.path());
        for (const QString id : {"dock", "modern", "focus", "island"}) {
            QFile f(settingsPath());
            QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
            f.write(QJsonDocument(fresh).toJson());
            f.close();
            d.applyLook(id);
            QCOMPARE(readJson(settingsPath()).value(kept).toObject(), (QJsonObject{{"second", second}}));
            QVERIFY2(look(d, id).value("current").toBool(), qPrintable(id));
        }
    }

    void ronin_is_current_on_a_fresh_install()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        QVERIFY(look(d, "ronin").value("current").toBool());
        QVERIFY(!look(d, "islands").value("current").toBool());
        QVERIFY(!look(d, "classic").value("current").toBool());
        QVERIFY(!look(d, "focus").value("current").toBool());
    }

    void apply_look_writes_its_keys_to_the_settings_file()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        d.applyLook("classic");
        const QJsonObject s = readJson(settingsPath());
        QCOMPARE(element(s, "barConfigs", "default").value("position").toInt(), 1);
        QCOMPARE(element(s, "dockConfigs", "dock").value("enabled").toBool(), false);
        QVERIFY(look(d, "classic").value("current").toBool());
        QVERIFY(!look(d, "ronin").value("current").toBool());
    }

    void look_leaves_other_keys_alone()
    {
        const QJsonObject before = readJson(settingsPath());
        DesktopSettings d(&cmd, looks(), home.path());
        d.applyLook("focus");
        QJsonObject after = readJson(settingsPath());
        for (const QString &key : before.keys())
            if (key != "barConfigs" && key != "dockConfigs")
                QCOMPARE(after.value(key), before.value(key));
        QJsonObject barBefore = element(before, "barConfigs", "default");
        QJsonObject barAfter = element(after, "barConfigs", "default");
        QCOMPARE(barAfter.value("autoHide").toBool(), true);
        barAfter.insert("autoHide", barBefore.value("autoHide"));
        QCOMPARE(barAfter, barBefore);  // the user's widgets and every other field kept
        QCOMPARE(after.value("barConfigs").toArray().size(), before.value("barConfigs").toArray().size());
    }

    void look_applies_without_dms_running()
    {
        cmd.exitCode = 1;
        DesktopSettings d(&cmd, looks(), home.path());
        d.applyLook("focus");
        QCOMPARE(element(readJson(settingsPath()), "dockConfigs", "dock").value("autoHide").toBool(), true);
    }

    void no_look_is_current_after_a_hand_change()
    {
        QJsonObject s = readJson(settingsPath());
        QJsonArray bars = s.value("barConfigs").toArray();
        QJsonObject bar = bars.at(0).toObject();
        bar.insert("position", 3);
        bars.replace(0, bar);
        s.insert("barConfigs", bars);
        QFile f(settingsPath());
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        f.write(QJsonDocument(s).toJson());
        f.close();
        DesktopSettings d(&cmd, looks(), home.path());
        QCOMPARE(d.looks().size(), 6);
        for (const QVariant &v : d.looks())
            QVERIFY2(!v.toMap().value("current").toBool(), qPrintable(v.toMap().value("id").toString()));
    }

    // A look can set a whole bar (every key of the old one goes) and null removes a key, so DMS
    // uses its own default. It stays current when DMS later adds keys of its own to the bar.
    void look_replaces_whole_objects_and_null_removes_keys()
    {
        QJsonObject settings = QJsonDocument::fromJson(readText(settingsPath()).toUtf8()).object();
        settings.insert("popupTransparency", 0.5);
        QFile f(settingsPath());
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        f.write(QJsonDocument(settings).toJson());
        f.close();
        DesktopSettings d(&cmd, looks(), home.path());
        d.applyLook("whole");
        settings = QJsonDocument::fromJson(readText(settingsPath()).toUtf8()).object();
        QVERIFY(!settings.contains("popupTransparency"));
        const QJsonObject bar = settings.value("barConfigs").toArray().first().toObject();
        QCOMPARE(bar, QJsonObject({{"id", "default"}, {"position", 0}, {"spacing", 2}}));
        QVERIFY(settings.contains("dockConfigs"));  // the rest stays
        QVERIFY(look(d, "whole").value("current").toBool());
        // DMS writes its own defaults into the bar: still this look
        QJsonArray bars = settings.value("barConfigs").toArray();
        QJsonObject withMore = bar;
        withMore.insert("islandNotch", true);
        bars[0] = withMore;
        settings.insert("barConfigs", bars);
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        f.write(QJsonDocument(settings).toJson());
        f.close();
        d.refresh();
        QVERIFY(look(d, "whole").value("current").toBool());
        QVERIFY(!look(d, "ronin").value("current").toBool());
    }

    // A look's hyprland.lua becomes the user's look.lua; a look without one removes it.
    void look_hyprland_file_is_copied_and_removed()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        const QString lua = home.path() + "/.config/hypr/roninos/look.lua";
        d.applyLook("sunset");
        QCOMPARE(readText(lua), readText(looks() + "/sunset/hyprland.lua"));
        QVERIFY(cmd.calls.contains("hyprctl reload"));
        QVERIFY(look(d, "sunset").value("current").toBool());
        cmd.calls.clear();
        d.applyLook("ronin");
        QVERIFY(!QFile::exists(lua));
        QVERIFY(cmd.calls.contains("hyprctl reload"));
    }

    void mode_switches_with_the_theme_ipc()
    {
        cmd.outputs.insert("dms ipc call theme getMode", "dark\n");
        DesktopSettings d(&cmd, looks(), home.path());
        QCOMPARE(d.mode(), QStringLiteral("dark"));
        d.setMode("light");
        QVERIFY(cmd.calls.contains("dms ipc call theme light"));
        QCOMPARE(d.mode(), QStringLiteral("light"));
    }

    // The shell sets GTK's theme and colour scheme, and keeps a theme chosen by hand: RoninHub doesn't
    // write over it (review 26 Dec).
    void mode_leaves_gtk_to_the_shell()
    {
        cmd.outputs.insert("gsettings get org.gnome.desktop.interface gtk-theme", "'adw-gtk3-dark'\n");
        DesktopSettings d(&cmd, looks(), home.path());
        cmd.calls.clear();
        d.setMode("light");
        QCOMPARE(cmd.calls, QStringList{"dms ipc call theme light"});
        cmd.calls.clear();
        d.setMode("dark");
        QCOMPARE(cmd.calls, QStringList{"dms ipc call theme dark"});
        // a mode that isn't one changes nothing
        cmd.calls.clear();
        d.setMode("blue");
        QVERIFY(cmd.calls.isEmpty());
    }
    // With no shell to do it, GTK apps follow all the same (the owner's PC stayed dark, 18 Dec).
    void mode_without_the_shell_sets_gtk_data()
    {
        QTest::addColumn<QString>("mode");
        QTest::addColumn<QString>("theme");   // as gsettings says it
        QTest::addColumn<QString>("scheme");
        QTest::addColumn<QString>("newTheme");
        QTest::newRow("light") << "light" << "'adw-gtk3-dark'\n" << "default" << "adw-gtk3";
        QTest::newRow("dark") << "dark" << "'adw-gtk3'\n" << "prefer-dark" << "adw-gtk3-dark";
        QTest::newRow("chosen by hand, light") << "light" << "'Breeze'\n" << "default" << QString();
        QTest::newRow("chosen by hand, dark") << "dark" << "'Adwaita'\n" << "prefer-dark" << QString();
        QTest::newRow("a name that begins the same") << "light" << "'adw-gtk3-mine'\n" << "default" << QString();
        QTest::newRow("not known") << "light" << QString() << "default" << QString();
    }
    void mode_without_the_shell_sets_gtk()
    {
        QFETCH(QString, mode);
        QFETCH(QString, theme);
        QFETCH(QString, scheme);
        QFETCH(QString, newTheme);
        cmd.exitCode = 1;
        cmd.outputs.insert("gsettings get org.gnome.desktop.interface gtk-theme", theme);
        DesktopSettings d(&cmd, looks(), home.path());
        cmd.calls.clear();
        d.setMode(mode);
        QStringList set = cmd.calls.filter("gsettings set");
        QVERIFY(set.removeOne("gsettings set org.gnome.desktop.interface color-scheme " + scheme));
        QCOMPARE(set, newTheme.isEmpty() ? QStringList() : QStringList{"gsettings set org.gnome.desktop.interface gtk-theme " + newTheme});
    }
    // Switched in the shell's own panel: RoninHub follows at once (its window turns light or dark).
    void mode_follows_a_switch_made_in_the_shell()
    {
        QDir().mkpath(QFileInfo(sessionPath()).path());   // the shell's folder
        DesktopSettings d(&cmd, looks(), home.path());
        QCOMPARE(d.mode(), QStringLiteral("dark"));
        QSignalSpy changed(&d, &DesktopSettings::changed);
        QFile f(sessionPath() + ".new");
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("{\"isLightMode\": true, \"wallpaperPath\": \"/x.jpg\"}");
        f.close();
        QVERIFY(QFile::rename(f.fileName(), sessionPath()));   // written as the shell does, by rename
        QTRY_COMPARE(d.mode(), QStringLiteral("light"));
        QVERIFY(changed.size() >= 1);
        QFile g(sessionPath());
        QVERIFY(g.open(QIODevice::WriteOnly | QIODevice::Truncate));
        g.write("{\"isLightMode\": false}");
        g.close();
        QTRY_COMPARE(d.mode(), QStringLiteral("dark"));
    }
    // review 20 Dec: the shell's folder not made yet when RoninHub starts (a first login): a switch
    // made later in the shell was never followed until RoninHub was opened again
    void mode_follows_the_shell_when_its_folder_comes_later()
    {
        QTemporaryDir fresh;
        DesktopSettings d(&cmd, looks(), fresh.path());
        QCOMPARE(d.mode(), QStringLiteral("dark"));
        const QString session = fresh.path() + "/.local/state/dms/session.json";
        QVERIFY(QDir().mkpath(QFileInfo(session).path()));
        QFile f(session + ".new");
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("{\"isLightMode\": true}");
        f.close();
        QVERIFY(QFile::rename(f.fileName(), session));
        QTRY_COMPARE(d.mode(), QStringLiteral("light"));
    }
    // Owner, 23 Dec: Light to Dark turned the desktop dark, and RoninHub stayed light with "Light"
    // marked until it was opened again. The shell answers before it saves, and it leaves
    // isLightMode out of its file when it is dark, its default.
    void mode_stays_where_it_was_switched_while_the_shell_saves()
    {
        shellWrites(sessionPath(), "{\"isLightMode\": true}");
        cmd.outputs.insert("dms ipc call theme getMode", "light\n");
        DesktopSettings d(&cmd, looks(), home.path());
        QCOMPARE(d.mode(), QStringLiteral("light"));
        QStringList seen;
        connect(&d, &DesktopSettings::changed, &d, [&] { seen << d.mode(); });
        d.setMode("dark");
        shellWrites(sessionPath() + ".other", "{}");   // the folder changes; the file still says light
        QCOMPARE(d.mode(), QStringLiteral("dark"));
        d.refresh();                                    // the page shown again; the shell still says light
        QCOMPARE(d.mode(), QStringLiteral("dark"));
        shellWrites(sessionPath(), "{\"wallpaperPath\": \"/x.jpg\"}");
        QCOMPARE(d.mode(), QStringLiteral("dark"));
        QVERIFY2(!seen.contains("light"), qPrintable(seen.join(' ')));
        // and back, quickly, the shell's saves coming late and one by one
        seen.clear();
        d.setMode("light");
        d.setMode("dark");
        d.setMode("light");
        shellWrites(sessionPath(), "{\"isLightMode\": true}");
        shellWrites(sessionPath(), "{}");
        shellWrites(sessionPath(), "{\"isLightMode\": true}");
        QCOMPARE(d.mode(), QStringLiteral("light"));
        QCOMPARE(seen, (QStringList{"light", "dark", "light"}));
    }
    // The shell's own switch (its panel, a shortcut), both ways: dark is a file without the key.
    void mode_follows_the_shell_back_to_dark()
    {
        shellWrites(sessionPath(), "{}");
        DesktopSettings d(&cmd, looks(), home.path());
        QCOMPARE(d.mode(), QStringLiteral("dark"));
        for (int i = 0; i < 3; ++i) {
            shellWrites(sessionPath(), "{\"isLightMode\": true}");
            QTRY_COMPARE(d.mode(), QStringLiteral("light"));
            shellWrites(sessionPath(), "{\"wallpaperPath\": \"/x.jpg\"}");
            QTRY_COMPARE(d.mode(), QStringLiteral("dark"));
        }
        // a file that says nothing (half written, gone) changes nothing
        shellWrites(sessionPath(), "{\"isLightMode\": true}");
        QTRY_COMPARE(d.mode(), QStringLiteral("light"));
        for (const char *text : {"", "{\"isLightMode\"", "[]"}) {
            shellWrites(sessionPath(), text);
            QCOMPARE(d.mode(), QStringLiteral("light"));
        }
        QVERIFY(QFile::remove(sessionPath()));
        QTest::qWait(60);
        QCOMPARE(d.mode(), QStringLiteral("light"));
    }
    // The shell said yes and stayed as it was: RoninHub shows what the desktop has, not what was asked.
    void mode_goes_back_when_the_shell_did_not_switch()
    {
        shellWrites(sessionPath(), "{\"isLightMode\": true}");
        cmd.outputs.insert("dms ipc call theme getMode", "light\n");
        DesktopSettings d(&cmd, looks(), home.path());
        d.setMode("dark");
        QCOMPARE(d.mode(), QStringLiteral("dark"));
        QTRY_COMPARE_WITH_TIMEOUT(d.mode(), QStringLiteral("light"), 6000);
    }
    // A theme or a look changed in the shell's own Settings: RoninHub marks it at once.
    void looks_and_themes_follow_the_shells_settings()
    {
        shellWrites(settingsPath(), "{}");
        DesktopSettings d(&cmd, looks(), home.path());
        d.setThemesDir(themes());
        const QString file = theme(d, "roninos").value("id").toString();
        QCOMPARE(file, QStringLiteral("roninos"));
        QVERIFY(!theme(d, "roninos").value("current").toBool());
        d.applyTheme("roninos");
        const QByteArray with = readText(settingsPath()).toUtf8();
        shellWrites(settingsPath(), "{}");
        QSignalSpy changed(&d, &DesktopSettings::changed);
        shellWrites(settingsPath(), with);
        QTRY_VERIFY(changed.size() >= 1);
        QVERIFY(theme(d, "roninos").value("current").toBool());
        // a setting RoninHub does not show: its cards are not drawn again
        changed.clear();
        QJsonObject other = QJsonDocument::fromJson(with).object();
        other.insert("somethingElse", 5);
        shellWrites(settingsPath(), QJsonDocument(other).toJson());
        QTest::qWait(100);
        QCOMPARE(changed.size(), 0);
    }
    void mode_without_dms_goes_to_the_session_file()
    {
        cmd.exitCode = 1;
        DesktopSettings d(&cmd, looks(), home.path());
        d.setMode("light");
        QCOMPARE(readJson(sessionPath()).value("isLightMode").toBool(), true);
        DesktopSettings again(&cmd, looks(), home.path());
        QCOMPARE(again.mode(), QStringLiteral("light"));
    }

    // Owner, 29 Dec: in KDE or GNOME these settings said "applied" and did nothing.
    void only_roninos_desktop_with_its_shell_has_these_settings_data()
    {
        QTest::addColumn<QByteArray>("desktop");
        QTest::addColumn<int>("shell");   // what `dms ipc` ends with
        QTest::addColumn<bool>("here");
        QTest::newRow("RoninOS") << QByteArray("Hyprland") << 0 << true;
        QTest::newRow("KDE, RoninOS open on another console") << QByteArray("KDE") << 0 << false;
        QTest::newRow("GNOME") << QByteArray("ubuntu:GNOME") << 0 << false;
        QTest::newRow("no desktop said") << QByteArray() << 0 << false;
        QTest::newRow("another shell in RoninOS") << QByteArray("Hyprland") << 1 << false;
        QTest::newRow("Dux Shell removed") << QByteArray("Hyprland") << -1 << false;
    }
    void only_roninos_desktop_with_its_shell_has_these_settings()
    {
        QFETCH(QByteArray, desktop);
        QFETCH(int, shell);
        QFETCH(bool, here);
        qputenv("XDG_CURRENT_DESKTOP", desktop);
        cmd.exitCode = shell;
        DesktopSettings d(&cmd, looks(), home.path());
        QCOMPARE(d.here(), here);
        d.lookForShell();
        QCOMPARE(d.here(), here);
        if (desktop != "Hyprland")   // the shell is another session's: not even asked
            QVERIFY2(cmd.calls.filter("dms").isEmpty(), qPrintable(cmd.calls.join(' ')));
    }
    // The shell starts again after a crash: one silence hides nothing. Gone for good, or back: followed.
    void the_settings_follow_the_shell()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        QSignalSpy here(&d, &DesktopSettings::hereChanged);
        cmd.exitCode = 1;
        d.lookForShell();
        QVERIFY(d.here());
        cmd.exitCode = 0;
        QTest::qWait(5500);
        QVERIFY(d.here());
        QCOMPARE(here.size(), 0);
        cmd.exitCode = 1;
        d.lookForShell();
        QVERIFY(d.here());
        QTRY_VERIFY_WITH_TIMEOUT(!d.here(), 8000);   // asked again by itself
        cmd.exitCode = 0;
        d.lookForShell();
        QVERIFY(d.here());
        QCOMPARE(here.size(), 2);
    }

    void advanced_opens_dms_settings_on_personalization()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        d.openAdvanced();
        QVERIFY(cmd.calls.contains("dms ipc call settings openWith personalization"));
    }
    void snap_assist_off_writes_its_flag_file()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        QVERIFY(d.snapAssist());
        d.setSnapAssist(false);
        QVERIFY(QFile::exists(home.path() + "/.config/roninos/snap-assist.off"));
        QVERIFY(!d.snapAssist());
        d.setSnapAssist(true);
        QVERIFY(!QFile::exists(home.path() + "/.config/roninos/snap-assist.off"));
    }

    void dynamic_tiling_is_off_until_switched_on()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        QVERIFY(!d.dynamicTiling());
        d.setDynamicTiling(true);
        QVERIFY(QFile::exists(home.path() + "/.config/roninos/tiling.on"));
        QVERIFY(d.dynamicTiling());
        QVERIFY(cmd.calls.contains("hyprctl reload"));  // Hyprland applies it at once
        QVERIFY(d.snapAssist());  // roninos-snap stands down by itself; the user's choice stays
        QVERIFY(!QFile::exists(home.path() + "/.config/roninos/snap-assist.off"));
        cmd.calls.clear();
        d.setDynamicTiling(false);
        QVERIFY(!QFile::exists(home.path() + "/.config/roninos/tiling.on"));
        QVERIFY(!d.dynamicTiling());
        QVERIFY(cmd.calls.contains("hyprctl reload"));
    }

    // The Windows key always opens the app launcher now: nothing in RoninHub switches an Overview.
    void there_is_no_overview_switch()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        QCOMPARE(d.metaObject()->indexOfProperty("overview"), -1);
        d.resetToDefault();
        QVERIFY(!QFile::exists(home.path() + "/.config/roninos/overview.off"));
    }

    void see_through_off_writes_user_lua_and_reloads()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        QVERIFY(d.seeThrough());
        d.setSeeThrough(false);
        const QString lua = readText(userLua());
        QVERIFY2(lua.contains("inactive_opacity = 1.0"), qPrintable(lua));
        QVERIFY(cmd.calls.contains("hyprctl reload"));
        QVERIFY(!d.seeThrough());
    }

    void animations_off_writes_user_lua()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        d.setAnimations(false);
        const QString lua = readText(userLua());
        QVERIFY2(lua.contains("animations = {") && lua.contains("enabled = false"), qPrintable(lua));
        QVERIFY(!lua.contains("inactive_opacity"));  // only the values that differ from RoninOS's
    }

    void switches_read_the_real_state()
    {
        QDir().mkpath(home.path() + "/.config/roninos");
        QFile(home.path() + "/.config/roninos/snap-assist.off").open(QIODevice::WriteOnly);
        {
            DesktopSettings d(&cmd, looks(), home.path());
            d.setSeeThrough(false);
            d.setAnimations(false);
        }
        DesktopSettings d(&cmd, looks(), home.path());
        QVERIFY(!d.snapAssist());
        QVERIFY(!d.seeThrough());
        QVERIFY(!d.animations());
    }

    // A settings.json the user broke by hand is never replaced by one holding only a look's keys.
    void broken_settings_file_is_left_alone()
    {
        QFile f(settingsPath());
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        f.write("{ \"barConfigs\": [ { \"id\": \"default\", }, ");
        f.close();
        const QString before = readText(settingsPath());
        DesktopSettings d(&cmd, looks(), home.path());
        QSignalSpy failed(&d, &DesktopSettings::failed);
        d.applyLook("classic");
        QCOMPARE(readText(settingsPath()), before);
        QCOMPARE(failed.count(), 1);
    }

    // DMS saves its settings when the theme changes: the look is written after the theme call,
    // so a reset never ends with the old look back.
    void reset_writes_the_look_after_the_theme_call()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        d.applyLook("classic");
        bool lookWrittenAtThemeCall = true;
        struct Spy : ICommands {
            std::function<void(const QString &)> on;
            int run(const QString &p, const QStringList &a, QString * = nullptr) override { on(p + ' ' + a.join(' ')); return 0; }
        } spy;
        spy.on = [&](const QString &call) {
            if (call.startsWith("dms ipc call theme"))
                lookWrittenAtThemeCall = readText(settingsPath()).contains("\"barLengthMode\": \"full\"") && !look(d, "classic").value("current").toBool();
        };
        DesktopSettings r(&spy, looks(), home.path());
        r.resetToDefault();
        QVERIFY(!lookWrittenAtThemeCall);
        QVERIFY(look(r, "ronin").value("current").toBool());
    }

    // dms (and anything else run) gets no open stdin: a program that reads it ends at once.
    void commands_run_with_stdin_closed()
    {
        ProcessCommands p;
        QElapsedTimer t;
        t.start();
        QCOMPARE(p.run("cat", {}), 0);
        QVERIFY2(t.elapsed() < 2000, qPrintable(QString::number(t.elapsed())));
    }

    // audit 20 Dec: RoninHub waited on the window's thread for commands whose answer it does not use:
    // a slow hyprctl (Hyprland busy) or dms froze the window. Those are started, not waited for.
    void a_switch_does_not_wait_for_hyprland_or_the_shell()
    {
        QTemporaryDir bin;
        for (const char *name : {"hyprctl", "dms", "gsettings"}) {
            QFile f(bin.filePath(name));
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write("#!/bin/sh\nsleep 4\n");
            f.close();
            f.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        }
        const QByteArray path = qgetenv("PATH");
        qputenv("PATH", QFile::encodeName(bin.path()) + ":" + path);
        ProcessCommands p;
        DesktopSettings d(&p, looks(), home.path());
        QElapsedTimer t;
        t.start();
        d.setDynamicTiling(true);
        d.setAnimations(false);
        d.openAdvanced();
        const qint64 took = t.elapsed();
        qputenv("PATH", path);
        // less than one of them takes; a busy PC took 1 to 3 s for the three without waiting (23 Dec)
        QVERIFY2(took < 3500, qPrintable(QString::number(took)));
        QVERIFY(d.dynamicTiling());
    }

    void reset_to_default_turns_everything_back_on_and_ronin()
    {
        DesktopSettings d(&cmd, looks(), home.path());
        d.applyLook("classic");
        d.setMode("light");
        d.setSnapAssist(false);
        d.setSeeThrough(false);
        d.setAnimations(false);
        d.setDynamicTiling(true);
        cmd.calls.clear();
        d.resetToDefault();
        QVERIFY(!d.dynamicTiling());
        QVERIFY(!QFile::exists(home.path() + "/.config/roninos/tiling.on"));
        QVERIFY(look(d, "ronin").value("current").toBool());
        QVERIFY(cmd.calls.contains("dms ipc call theme dark"));
        QVERIFY(d.snapAssist() && d.seeThrough() && d.animations());
        QVERIFY(!QFile::exists(userLua()));
        QVERIFY(!QFile::exists(home.path() + "/.config/roninos/snap-assist.off"));
    }
};

QTEST_GUILESS_MAIN(TestDesktop)
#include "tst_desktop.moc"
