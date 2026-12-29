#include "desktopsettings.h"
#include "commands.h"
#include "filewatch.h"
#include "jsonfile.h"
#include "pluginplaces.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QPointer>
#include <QSaveFile>
#include <QUrl>



DesktopSettings::DesktopSettings(ICommands *cmd, const QString &looksDir, const QString &home, QObject *parent)
    : QObject(parent), m_cmd(cmd), m_looksDir(looksDir), m_home(home),
      m_ours(qEnvironmentVariable("XDG_CURRENT_DESKTOP").split(QLatin1Char(':')).contains(QLatin1String("Hyprland")))
{
    m_again.setSingleShot(true);
    connect(&m_again, &QTimer::timeout, this, &DesktopSettings::lookForShell);
    m_switching.setSingleShot(true);
    m_switching.setInterval(3000);
    connect(&m_switching, &QTimer::timeout, this, &DesktopSettings::followSessionMode);
    refresh();
    connect(new FileWatch(m_home, {sessionPath()}, this), &FileWatch::changed, this, &DesktopSettings::followSessionMode);
    connect(new FileWatch(m_home, {settingsPath()}, this), &FileWatch::changed, this, &DesktopSettings::followSettings);
}

// The shell keeps light/dark in its session file and writes it when the mode is switched, here or in
// its own panel. It leaves out what equals its default: no isLightMode means dark. A file that can't
// be read (half written, gone) says nothing.
// It answers a switch before it saves it: until then the file still has the old mode, and following
// it put RoninHub back to light on a desktop gone dark (owner, 23 Dec).
void DesktopSettings::followSessionMode()
{
    if (m_switching.isActive() || !QFileInfo::exists(sessionPath()))
        return;
    const std::optional<QJsonObject> session = readJsonObjectToChange(sessionPath());
    if (!session)
        return;
    const QString mode = session->value(QStringLiteral("isLightMode")).toBool() ? QStringLiteral("light") : QStringLiteral("dark");
    if (mode == m_mode)
        return;
    m_mode = mode;
    emit changed();
}

// Only when a card would look different: each change draws them all again, and the shell saves often.
void DesktopSettings::followSettings()
{
    if (!readJsonObjectToChange(settingsPath()))
        return;   // half written
    QVariantList cards{QVariant(looks()), QVariant(themes())};
    if (cards == m_cards)
        return;
    m_cards = std::move(cards);
    emit changed();
}

QString DesktopSettings::settingsPath() const { return m_home + QStringLiteral("/.config/dms/settings.json"); }
QString DesktopSettings::sessionPath() const { return m_home + QStringLiteral("/.local/state/dms/session.json"); }

// Every folder in the looks dir with a look.json is a look; adding one needs no code. The first one
// (the lowest "order") is the default.
QList<DesktopSettings::Look> DesktopSettings::readLooks() const
{
    QList<Look> out;
    const QDir dir(m_looksDir);
    for (const QString &id : dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name)) {
        const QJsonObject o = readJsonObject(dir.filePath(id + QStringLiteral("/look.json")));
        const QJsonObject keys = o.value(QStringLiteral("keys")).toObject();
        if (keys.isEmpty())
            continue;
        out << Look{id, o.value(QStringLiteral("name")).toString(id), o.value(QStringLiteral("summary")).toString(), keys,
                    o.value(QStringLiteral("order")).toInt(100)};
    }
    std::stable_sort(out.begin(), out.end(), [](const Look &a, const Look &b) { return a.order < b.order; });
    return out;
}

QVariantList DesktopSettings::looks() const
{
    const QJsonObject settings = withoutBarPlugins(readJsonObject(settingsPath()), installedPluginIds(m_home));
    QVariantList out;
    for (const Look &l : m_looks) {
        bool current = true;
        for (auto it = l.keys.begin(); it != l.keys.end() && current; ++it)
            current = jsonMatches(jsonValueAt(settings, it.key().split(QLatin1Char('/'))), it.value());
        const QString png = screenshot(m_looksDir + QLatin1Char('/') + l.id);
        out << QVariantMap{{QStringLiteral("id"), l.id},
                           {QStringLiteral("name"), l.name},
                           {QStringLiteral("summary"), l.summary},
                           {QStringLiteral("image"), QFileInfo::exists(png) ? QUrl::fromLocalFile(png).toString() : QString()},
                           {QStringLiteral("current"), current}};
    }
    return out;
}

QString DesktopSettings::mode() const { return m_mode; }

// A card's picture: in light mode its screenshot-light.png when there is one.
QString DesktopSettings::screenshot(const QString &dir) const
{
    const QString light = dir + QStringLiteral("/screenshot-light.png");
    return m_mode == QLatin1String("light") && QFileInfo::exists(light) ? light : dir + QStringLiteral("/screenshot.png");
}
QVariantMap DesktopSettings::modeImages() const
{
    QVariantMap out;
    for (const QString &mode : {QStringLiteral("dark"), QStringLiteral("light")}) {
        const QString png = m_looksDir + QLatin1Char('/') + mode + QStringLiteral(".png");
        out.insert(mode, QFileInfo::exists(png) ? QUrl::fromLocalFile(png).toString() : QString());
    }
    return out;
}

// Said when a change could not be written: the confirmation shown first is replaced by it.
static const QString kNotSaved = QStringLiteral("That change couldn't be saved, so your settings are as they were.");

void DesktopSettings::applyLook(const QString &id)
{
    for (const Look &l : std::as_const(m_looks)) {
        if (l.id != id)
            continue;
        const std::optional<QJsonObject> file = readJsonObjectToChange(settingsPath());
        if (!file) {
            emit failed(QStringLiteral("Your desktop settings file can't be read, so it was left as it is."));
            return;
        }
        QJsonObject before = *file;
        // The bar's style from before the frame, which Dux Shell puts back once the frame is gone: over the new
        // look's. Only of a bar this look sets whole; any other keeps its own.
        const QString kept = QStringLiteral("connectedFrameBarStyleBackups");
        QJsonObject styles = before.value(kept).toObject();
        for (auto it = l.keys.begin(); it != l.keys.end(); ++it)
            if (it.key().startsWith(QLatin1String("barConfigs/")) && it.key().count(QLatin1Char('/')) == 1)
                styles.remove(it.key().section(QLatin1Char('/'), 1, 1));
        if (before.contains(kept))
            before.insert(kept, styles);
        QJsonValue settings = before;
        for (auto it = l.keys.begin(); it != l.keys.end(); ++it)
            settings = withJsonValue(settings, it.key().split(QLatin1Char('/')), it.value());
        for (const QString &plugin : pluginsInBar(*file, installedPluginIds(m_home)))   // they stay in the new bar
            settings = withPlugin(settings.toObject(), plugin, {}, PluginPlace::Bar);
        // Dux Shell watches this file and applies the change at once.
        if (!writeJsonObject(settingsPath(), settings.toObject())) {
            emit failed(kNotSaved);
            return;
        }
        // Hyprland bits of the look, read by the session's hyprland.lua; none for a look without them.
        const QString lua = m_home + QStringLiteral("/.config/hypr/roninos/look.lua");
        const QString own = m_looksDir + QLatin1Char('/') + l.id + QStringLiteral("/hyprland.lua");
        if (QFile::exists(own) || QFile::exists(lua)) {
            QFile::remove(lua);
            if (QFile::exists(own)) {
                QDir().mkpath(QFileInfo(lua).absolutePath());
                if (!QFile::copy(own, lua))
                    emit failed(kNotSaved);
                QFile::setPermissions(lua, QFile::ReadOwner | QFile::WriteOwner | QFile::ReadGroup | QFile::ReadOther);
            } else if (QFile::exists(lua)) {
                emit failed(kNotSaved);
            }
            m_cmd->start(QStringLiteral("hyprctl"), {QStringLiteral("reload")});   // not waited for (audit 20 Dec)
        }
        emit changed();
        return;
    }
}

void DesktopSettings::setMode(const QString &mode)
{
    if (mode != QLatin1String("light") && mode != QLatin1String("dark"))
        return;
    const bool shellDidIt = m_cmd->run(QStringLiteral("dms"), {QStringLiteral("ipc"), QStringLiteral("call"), QStringLiteral("theme"), mode}) == 0;
    if (!shellDidIt) {
        std::optional<QJsonObject> file = readJsonObjectToChange(sessionPath());
        if (!file) {
            emit failed(QStringLiteral("Your desktop settings file can't be read, so it was left as it is."));
            return;
        }
        QJsonObject session = *file;
        session.insert(QStringLiteral("isLightMode"), mode == QLatin1String("light"));
        if (!writeJsonObject(sessionPath(), session)) {
            emit failed(kNotSaved);
            return;
        }
    }
    m_mode = mode;
    m_switching.start();
    if (!shellDidIt)
        setGtkMode();
    emit changed();
}

// What the shell does for GTK apps, when it isn't there to do it. A theme chosen by hand stays.
void DesktopSettings::setGtkMode()
{
    const QString iface = QStringLiteral("org.gnome.desktop.interface");
    m_cmd->start(QStringLiteral("gsettings"), {QStringLiteral("set"), iface, QStringLiteral("color-scheme"),
                                             m_mode == QLatin1String("light") ? QStringLiteral("default") : QStringLiteral("prefer-dark")});
    m_cmd->ask(QStringLiteral("gsettings"), {QStringLiteral("get"), iface, QStringLiteral("gtk-theme")}, 5000,
               [self = QPointer(this), iface](int, const QString &out) {
        const QString theme = out.trimmed();
        if (self && (theme == QLatin1String("'adw-gtk3'") || theme == QLatin1String("'adw-gtk3-dark'")))
            self->m_cmd->start(QStringLiteral("gsettings"), {QStringLiteral("set"), iface, QStringLiteral("gtk-theme"),
                                                         self->m_mode == QLatin1String("light") ? QStringLiteral("adw-gtk3") : QStringLiteral("adw-gtk3-dark")});
    });
}

void DesktopSettings::openAdvanced()
{
    m_cmd->start(QStringLiteral("dms"), {QStringLiteral("ipc"), QStringLiteral("call"), QStringLiteral("settings"),
                                         QStringLiteral("openWith"), QStringLiteral("personalization")});
}

static const QStringList kGetMode{QStringLiteral("ipc"), QStringLiteral("call"), QStringLiteral("theme"), QStringLiteral("getMode")};

void DesktopSettings::lookForShell()
{
    if (m_ours)
        m_cmd->ask(QStringLiteral("dms"), kGetMode, 5000, [self = QPointer(this)](int code, const QString &) {
            if (self)
                self->shellAnswered(code == 0);
        });
}

// KDE, GNOME, or another shell in the place of Dux Shell: nothing on these pages would do anything there.
// One answer brings them back; only two silences some seconds apart take them away. While it is silent it is asked
// again by itself: a shell that comes back, or that starts after RoninHub, needs nothing from the person.
void DesktopSettings::shellAnswered(bool yes)
{
    if (!m_ours || (!yes && m_again.isActive()))   // silent already: the next time asked says
        return;
    m_silent = yes ? 0 : m_silent + 1;
    if (yes)
        m_again.stop();
    else
        m_again.start(m_silent == 1 ? 5000 : 10000);
    if (m_silent == 1 || yes == m_here)
        return;
    m_here = yes;
    emit hereChanged();
}

void DesktopSettings::refresh()
{
    m_looks = readLooks();
    if (m_switching.isActive()) {   // the shell may still answer with the mode before
        emit changed();
        return;
    }
    QString out;
    const bool answered = m_ours && m_cmd->run(QStringLiteral("dms"), kGetMode, &out) == 0;
    shellAnswered(answered);
    if (answered && (out.trimmed() == QLatin1String("light") || out.trimmed() == QLatin1String("dark")))
        m_mode = out.trimmed();
    else
        m_mode = readJsonObject(sessionPath()).value(QStringLiteral("isLightMode")).toBool() ? QStringLiteral("light") : QStringLiteral("dark");
    emit changed();
}

namespace {
const QString kOpaque = QStringLiteral("decoration = { inactive_opacity = 1.0 },");
const QString kStill = QStringLiteral("animations = { enabled = false },");

QString readText(const QString &path)
{
    QFile f(path);
    return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
}

bool setFlag(const QString &path, bool present)
{
    if (!present)
        return QFile::remove(path) || !QFile::exists(path);
    QDir().mkpath(QFileInfo(path).absolutePath());
    QFile f(path);
    return f.open(QIODevice::WriteOnly);
}
}  // namespace

QString DesktopSettings::flagPath(const QString &name) const { return m_home + QStringLiteral("/.config/roninos/") + name; }
QString DesktopSettings::userLuaPath() const { return m_home + QStringLiteral("/.config/hypr/roninos/user.lua"); }

bool DesktopSettings::snapAssist() const { return !QFile::exists(flagPath(QStringLiteral("snap-assist.off"))); }
bool DesktopSettings::seeThrough() const { return !readText(userLuaPath()).contains(kOpaque); }
bool DesktopSettings::animations() const { return !readText(userLuaPath()).contains(kStill); }

bool DesktopSettings::dynamicTiling() const { return QFile::exists(flagPath(QStringLiteral("tiling.on"))); }

// Hyprland's config reads tiling.on at load: reload so new windows follow it at once.
void DesktopSettings::setDynamicTiling(bool on)
{
    if (!setFlag(flagPath(QStringLiteral("tiling.on")), on)) {
        emit failed(kNotSaved);
        return;
    }
    m_cmd->start(QStringLiteral("hyprctl"), {QStringLiteral("reload")});   // not waited for (audit 20 Dec)
    emit changed();
}

// roninos-snap reads these flag files at every use.
void DesktopSettings::setSnapAssist(bool on)
{
    if (!setFlag(flagPath(QStringLiteral("snap-assist.off")), !on)) {
        emit failed(kNotSaved);
        return;
    }
    emit changed();
}

void DesktopSettings::setSeeThrough(bool on) { writeUserLua(on, animations()); }
void DesktopSettings::setAnimations(bool on) { writeUserLua(seeThrough(), on); }

// Hyprland's config loads this file last; it holds only what differs from RoninOS's defaults.
void DesktopSettings::writeUserLua(bool seeThrough, bool animations)
{
    bool saved = true;
    if (seeThrough && animations) {
        saved = QFile::remove(userLuaPath()) || !QFile::exists(userLuaPath());
    } else {
        QString lua = QStringLiteral("-- RoninHub's Desktop switches. RoninHub rewrites this file: change them there.\nhl.config({\n");
        if (!seeThrough)
            lua += QStringLiteral("\t") + kOpaque + QLatin1Char('\n');
        if (!animations)
            lua += QStringLiteral("\t") + kStill + QLatin1Char('\n');
        lua += QStringLiteral("})\n");
        QDir().mkpath(QFileInfo(userLuaPath()).absolutePath());
        QSaveFile f(userLuaPath());
        saved = f.open(QIODevice::WriteOnly) && f.write(lua.toUtf8()) == lua.toUtf8().size() && f.commit();
    }
    if (!saved) {
        emit failed(kNotSaved);
        return;
    }
    m_cmd->start(QStringLiteral("hyprctl"), {QStringLiteral("reload")});   // not waited for (audit 20 Dec)
    emit changed();
}

void DesktopSettings::resetToDefault()
{
    // DMS saves its settings when the theme changes; the look goes last so that save can't undo it.
    setMode(QStringLiteral("dark"));
    setSnapAssist(true);
    if (dynamicTiling())
        setDynamicTiling(false);
    if (QFile::exists(userLuaPath()))
        writeUserLua(true, true);
    applyTheme(QStringLiteral("roninos"));
    if (!m_looks.isEmpty())
        applyLook(m_looks.first().id);
}

// Every folder in the themes dir with a theme.json is a colour theme: its colors.json, or the
// file theme.json names (RoninOS's own colours ship with the desktop).
QList<DesktopSettings::Theme> DesktopSettings::readThemes() const
{
    QList<Theme> out;
    if (m_themesDir.isEmpty())
        return out;
    const QDir dir(m_themesDir);
    for (const QString &id : dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name)) {
        const QString meta = dir.filePath(id + QStringLiteral("/theme.json"));
        if (!QFile::exists(meta))
            continue;
        const QJsonObject o = readJsonObject(meta);
        const QString file = o.value(QStringLiteral("file")).toString(dir.filePath(id + QStringLiteral("/colors.json")));
        out << Theme{id, o.value(QStringLiteral("name")).toString(id), o.value(QStringLiteral("summary")).toString(),
                     o.value(QStringLiteral("summaryLight")).toString(), file,
                     o.value(QStringLiteral("order")).toInt(100)};
    }
    std::stable_sort(out.begin(), out.end(), [](const Theme &a, const Theme &b) { return a.order < b.order; });
    return out;
}

QVariantList DesktopSettings::themes() const
{
    const QJsonObject settings = readJsonObject(settingsPath());
    const bool custom = settings.value(QStringLiteral("currentThemeName")).toString() == QLatin1String("custom");
    const QString inUse = settings.value(QStringLiteral("customThemeFile")).toString();
    QVariantList out;
    for (const Theme &t : m_themes) {
        const QString png = screenshot(m_themesDir + QLatin1Char('/') + t.id);
        out << QVariantMap{{QStringLiteral("id"), t.id},
                           {QStringLiteral("name"), t.name},
                           {QStringLiteral("summary"), m_mode == QLatin1String("light") && !t.summaryLight.isEmpty() ? t.summaryLight : t.summary},
                           {QStringLiteral("image"), QFileInfo::exists(png) ? QUrl::fromLocalFile(png).toString() : QString()},
                           {QStringLiteral("current"), custom && inUse == t.file}};
    }
    return out;
}

void DesktopSettings::setThemesDir(const QString &dir)
{
    m_themesDir = dir;
    m_themes = readThemes();
    emit changed();
}

// A theme only names the colours Dux Shell uses: the look, the wallpaper and the mode stay.
void DesktopSettings::applyTheme(const QString &id)
{
    for (const Theme &t : std::as_const(m_themes)) {
        if (t.id != id)
            continue;
        const std::optional<QJsonObject> file = readJsonObjectToChange(settingsPath());
        if (!file) {
            emit failed(QStringLiteral("Your desktop settings file can't be read, so it was left as it is."));
            return;
        }
        QJsonObject settings = *file;
        settings.insert(QStringLiteral("currentThemeName"), QStringLiteral("custom"));
        settings.insert(QStringLiteral("customThemeFile"), t.file);
        if (settings.contains(QStringLiteral("currentThemeCategory")))   // "registry": one from Plugins & Themes was in use
            settings.insert(QStringLiteral("currentThemeCategory"), QStringLiteral("custom"));
        if (!writeJsonObject(settingsPath(), settings)) {  // Dux Shell watches this file
            emit failed(kNotSaved);
            return;
        }
        emit changed();
        return;
    }
}
