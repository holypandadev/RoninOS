#include "extras.h"
#include "commands.h"
#include "desktopsettings.h"
#include "filewatch.h"
#include "jsonfile.h"
#include "pluginneeds.h"
#include "pluginplaces.h"

#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QRegularExpression>
#include <QSaveFile>
#include <QStandardPaths>
#include <QTimer>
#include <QUrl>
#include <algorithm>
#include <utility>

namespace {
// Everything in the registry was written by other people: only known fields, in known shapes, get through.
bool okId(const QString &id)
{
    static const QRegularExpression re(QStringLiteral("^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$"));   // a folder's name too
    return re.match(id).hasMatch();
}
QString plain(const QJsonValue &v, int max)
{
    QString s;
    for (const QChar c : v.toString()) {
        const bool drawn = c.isPrint() && c.category() != QChar::Other_Format;   // no direction marks
        s += drawn || c.isSurrogate() ? c : QLatin1Char(' ');
    }
    s = s.simplified();
    return s.size() > max ? s.left(max - 1).trimmed() + QChar(0x2026) : s;
}
QString https(const QJsonValue &v)
{
    const QUrl url(v.toString(), QUrl::StrictMode);
    return url.isValid() && url.scheme() == QLatin1String("https") && !url.host().isEmpty() ? url.toString(QUrl::FullyEncoded) : QString();
}
QStringList strings(const QJsonValue &v, int max = 60)
{
    QStringList out;
    for (const QJsonValue &one : v.toArray())
        if (const QString s = plain(one, max); !s.isEmpty())
            out << s;
    return out;
}
QString categoryOf(QString c)
{
    static const QStringList known{QStringLiteral("utilities"), QStringLiteral("monitoring"), QStringLiteral("system"), QStringLiteral("appearance"),
                                   QStringLiteral("productivity"), QStringLiteral("media"), QStringLiteral("networking")};
    if (c == QLatin1String("utility"))
        c = QStringLiteral("utilities");
    else if (c == QLatin1String("network"))
        c = QStringLiteral("networking");
    else if (c == QLatin1String("audio"))
        c = QStringLiteral("media");
    return known.contains(c) ? c : QStringLiteral("other");
}

// A theme's colours for one mode, as Dux Shell draws it before the person picks a flavour: its own, then
// its default flavour's (or variant's), then the default accent's.
const QStringList kColours{QStringLiteral("background"), QStringLiteral("surface"), QStringLiteral("surfaceContainer"), QStringLiteral("surfaceContainerHigh"),
                           QStringLiteral("surfaceText"), QStringLiteral("surfaceVariantText"), QStringLiteral("primary"), QStringLiteral("secondary"),
                           QStringLiteral("outline")};
void lay(QVariantMap &colours, const QJsonObject &from)
{
    static const QRegularExpression hex(QStringLiteral("^#([0-9A-Fa-f]{3}|[0-9A-Fa-f]{6})$"));
    for (const QString &key : kColours)
        if (const QString c = from.value(key).toString(); hex.match(c).hasMatch())
            colours.insert(key, c);
}
QJsonObject withId(const QJsonArray &list, const QString &id)
{
    for (const QJsonValue &v : list)
        if (v.toObject().value(QStringLiteral("id")).toString() == id)
            return v.toObject();
    return {};
}
QVariantMap palette(const QJsonObject &theme, const QString &mode)
{
    QVariantMap out;
    lay(out, theme.value(mode).toObject());
    const QJsonObject variants = theme.value(QStringLiteral("variants")).toObject();
    const QJsonArray flavours = variants.value(QStringLiteral("flavors")).toArray(), options = variants.value(QStringLiteral("options")).toArray();
    if (!flavours.isEmpty()) {
        const QJsonObject defaults = variants.value(QStringLiteral("defaults")).toObject().value(mode).toObject();
        const QString flavour = defaults.value(QStringLiteral("flavor")).toString();
        lay(out, withId(flavours, flavour).value(mode).toObject());
        lay(out, withId(variants.value(QStringLiteral("accents")).toArray(), defaults.value(QStringLiteral("accent")).toString()).value(flavour).toObject());
    } else if (!options.isEmpty()) {
        QJsonObject option = withId(options, variants.value(QStringLiteral("default")).toString());
        lay(out, (option.isEmpty() ? options.first().toObject() : option).value(mode).toObject());
    }
    return out.contains(QStringLiteral("primary")) && (out.contains(QStringLiteral("surface")) || out.contains(QStringLiteral("background"))) ? out : QVariantMap();
}
} // namespace

ExtrasFetch registryFetch(QObject *parent)
{
    // screenshots and tests on a real build: the registry's answers from a folder
    if (const QString dir = qEnvironmentVariable("RONINHUB_EXTRAS_DIR"); !dir.isEmpty())
        return [dir](const QString &what, std::function<void(const QByteArray &)> done) {
            QFile f(dir + QLatin1Char('/') + what + QStringLiteral(".json"));
            done(f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray());
        };
    auto *nam = new QNetworkAccessManager(parent);
    return [nam](const QString &what, std::function<void(const QByteArray &)> done) {
        QNetworkRequest req(QUrl(QStringLiteral("https://api.duxlabs.dev/") + what));
        req.setHeader(QNetworkRequest::UserAgentHeader, QStringLiteral("RoninHub"));
        req.setTransferTimeout(20000);
        QNetworkReply *reply = nam->get(req);
        QObject::connect(reply, &QNetworkReply::downloadProgress, reply, [reply](qint64 got, qint64) {
            if (got > (qint64(16) << 20))
                reply->abort();
        });
        QObject::connect(reply, &QNetworkReply::finished, nam, [reply, done = std::move(done)] {
            reply->deleteLater();
            done(reply->error() == QNetworkReply::NoError ? reply->readAll() : QByteArray());
        });
    };
}

Extras::Extras(ICommands *cmd, DesktopSettings *desktop, const QString &home, const QString &cacheDir, ExtrasFetch fetch, QObject *parent)
    : QObject(parent), m_cmd(cmd), m_desktop(desktop), m_home(home), m_cacheDir(cacheDir), m_fetch(std::move(fetch))
{
    // installed, removed or switched in Dux Shell's own Settings
    connect(new FileWatch(m_home, {dms(QStringLiteral("settings.json")), dms(QStringLiteral("plugin_settings.json")),
                                   dms(QStringLiteral("plugins/any")), dms(QStringLiteral("themes/any"))}, this),
            &FileWatch::changed, this, &Extras::look);
}

Extras::~Extras()
{
    for (const QString &id : std::as_const(m_leaving))
        if (!themeInUse(id))
            deleteThemeFolder(id);
}

bool Extras::fits(const QJsonObject &p, const QString &shellVersion)
{
    const auto runsOn = [&p](const char *key, const QString &ours) {
        const QJsonArray list = p.value(QLatin1String(key)).toArray();
        return list.isEmpty() || list.contains(QStringLiteral("any")) || list.contains(ours);
    };
    if (!runsOn("compositors", QStringLiteral("hyprland")) || !runsOn("distro", QStringLiteral("debian")))
        return false;
    if (p.value(QStringLiteral("status")).toArray().contains(QStringLiteral("broken")))
        return false;
    if (p.value(QStringLiteral("app")).isObject())   // for another Dux app, not the shell
        return false;
    static const QRegularExpression need(QStringLiteral("^(>=?)\\s*(\\d+)\\.(\\d+)(?:\\.(\\d+))?")), have(QStringLiteral("(\\d+)\\.(\\d+)(?:\\.(\\d+))?"));
    const auto n = need.match(p.value(QStringLiteral("requires_dms")).toString()), h = have.match(shellVersion);
    if (!n.hasMatch() || !h.hasMatch())
        return true;
    for (int i = 0; i < 3; ++i) {
        const int want = n.captured(i + 2).toInt(), is = h.captured(i + 1).toInt();
        if (want != is)
            return is > want;
    }
    return n.captured(1) == QLatin1String(">=");
}

void Extras::refresh()
{
    if (m_state == QLatin1String("loading"))
        return;
    if (m_state != QLatin1String("ready")) {
        m_cmd->run(QStringLiteral("dpkg-query"), {QStringLiteral("-W"), QStringLiteral("-f=${Version}"), QStringLiteral("dms")}, &m_shellVersion);
        bool cached = true;
        for (const QString &what : {QStringLiteral("plugins"), QStringLiteral("themes")}) {
            QFile f(m_cacheDir + QLatin1Char('/') + what + QStringLiteral(".json"));
            cached = f.open(QIODevice::ReadOnly) && read(what, f.readAll()) && cached;
        }
        m_state = cached ? QStringLiteral("ready") : QStringLiteral("loading");
    }
    rebuild();
    if (!m_read.isValid() || m_read.secsTo(QDateTime::currentDateTime()) > 3600)
        fetch();
}

void Extras::retry()
{
    m_state = QStringLiteral("loading");
    emit changed();
    fetch();
}

void Extras::fetch()
{
    if (m_pending > 0)
        return;
    m_pending = 2;
    for (const QString &what : {QStringLiteral("plugins"), QStringLiteral("themes")})
        m_fetch(what, [this, what](const QByteArray &json) {
            if (read(what, json)) {
                QDir().mkpath(m_cacheDir);
                QSaveFile f(m_cacheDir + QLatin1Char('/') + what + QStringLiteral(".json"));
                if (f.open(QIODevice::WriteOnly) && f.write(json) == json.size())
                    f.commit();
            }
            if (--m_pending > 0)
                return;
            const bool all = !m_registry.isEmpty() && !m_themeRegistry.isEmpty();
            if (all)
                m_read = QDateTime::currentDateTime();
            m_state = all ? QStringLiteral("ready") : QStringLiteral("error");
            rebuild();
        });
}

// An answer that is not the registry (a login page, half a file) leaves what there was.
bool Extras::read(const QString &what, const QByteArray &json)
{
    const QJsonArray list = QJsonDocument::fromJson(json).object().value(what).toArray();
    if (list.isEmpty())
        return false;
    (what == QLatin1String("plugins") ? m_registry : m_themeRegistry) = list;
    return true;
}

static QString agreedFile(const QString &home) { return home + QStringLiteral("/.local/state/roninhub/plugins-agreed"); }
bool Extras::agreed() const { return QFile::exists(agreedFile(m_home)); }
void Extras::agree()
{
    QDir().mkpath(QFileInfo(agreedFile(m_home)).path());
    QFile f(agreedFile(m_home));
    if (f.open(QIODevice::WriteOnly))
        f.close();
    emit changed();
}

void Extras::rebuild()
{
    const QHash<QString, QString> packages = m_packages.install ? pluginNeedPackages() : QHash<QString, QString>{};
    const QSet<QString> have = m_packages.installed ? m_packages.installed() : QSet<QString>{};
    QHash<QString, bool> programs;
    const auto needsOf = [&](const QJsonObject &p) {
        return pluginNeeds(strings(p.value(QStringLiteral("dependencies"))), packages, have, [&programs](const QString &program) {
            if (!programs.contains(program))
                programs.insert(program, !QStandardPaths::findExecutable(program).isEmpty());
            return programs.value(program);
        });
    };
    const QJsonObject switches = readJsonObject(dms(QStringLiteral("plugin_settings.json"))), settings = readJsonObject(dms(QStringLiteral("settings.json")));

    // what is installed: a folder (or a link to one) with its plugin.json
    QHash<QString, QJsonObject> installed;
    const QDir plugins(dms(QStringLiteral("plugins")));
    for (const QString &name : plugins.entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name)) {
        const QJsonObject manifest = readJsonObject(plugins.filePath(name + QStringLiteral("/plugin.json")));
        if (const QString id = manifest.value(QStringLiteral("id")).toString(); okId(id))
            installed.insert(id, manifest);
    }
    // what goes out with each one: brought by RoninHub, and no other plugin here uses it
    const QSet<QString> removable = m_packages.removable && !installed.isEmpty() ? m_packages.removable() : QSet<QString>{};
    QHash<QString, QSet<QString>> uses;
    if (!removable.isEmpty()) {
        for (auto it = installed.cbegin(); it != installed.cend(); ++it)
            uses.insert(it.key(), pluginUses(strings(it.value().value(QStringLiteral("dependencies")))
                                                 + strings(it.value().value(QStringLiteral("requires"))), packages));   // its old name
        for (const QJsonValue &v : std::as_const(m_registry))
            if (const QString id = v.toObject().value(QStringLiteral("id")).toString(); uses.contains(id))
                uses[id] += pluginUses(strings(v.toObject().value(QStringLiteral("dependencies"))), packages);
    }
    const auto takes = [&](const QString &id) {
        QSet<QString> out = uses.value(id) & removable;
        for (auto it = uses.cbegin(); it != uses.cend(); ++it)
            if (it.key() != id)
                out -= it.value();
        QStringList sorted(out.begin(), out.end());
        sorted.sort();
        return sorted;
    };
    m_plugins.clear();
    const auto add = [&](const QJsonObject &p, const QString &id) {
        const bool here = installed.contains(id);
        const bool desktop = here && installed.value(id).value(QStringLiteral("type")).toString() == QLatin1String("desktop");
        const QStringList capabilities = strings(p.value(QStringLiteral("capabilities")));
        QStringList places;
        static const QList<QPair<QString, QString>> kPlaces{{QStringLiteral("dankbar-widget"), QStringLiteral("Bar")},
            {QStringLiteral("control-center"), QStringLiteral("Control centre")}, {QStringLiteral("launcher"), QStringLiteral("App launcher")},
            {QStringLiteral("desktop-widget"), QStringLiteral("Desktop")}, {QStringLiteral("dash-tab"), QStringLiteral("Dashboard")},
            {QStringLiteral("dash-card"), QStringLiteral("Dashboard")}};
        for (const auto &[key, name] : kPlaces)
            if (capabilities.contains(key) && !places.contains(name))
                places << name;
        const QStringList status = strings(p.value(QStringLiteral("status")));
        m_plugins << QVariantMap{{QStringLiteral("id"), id},
                                 {QStringLiteral("name"), plain(p.value(QStringLiteral("name")), 60)},
                                 {QStringLiteral("author"), plain(p.value(QStringLiteral("author")), 40)},
                                 {QStringLiteral("description"), plain(p.value(QStringLiteral("description")), 600)},
                                 {QStringLiteral("category"), categoryOf(p.value(QStringLiteral("category")).toString())},
                                 {QStringLiteral("places"), places},
                                 {QStringLiteral("brings"), needsOf(p).packages},   // installed with it
                                 {QStringLiteral("takes"), here && !m_registry.isEmpty() ? takes(id) : QStringList{}},   // removed with it
                                 {QStringLiteral("repo"), https(p.value(QStringLiteral("repo")))},
                                 {QStringLiteral("thumb"), https(p.value(QStringLiteral("thumbUrl")))},
                                 {QStringLiteral("picture"), https(p.value(QStringLiteral("previewUrl")))},
                                 {QStringLiteral("reviewed"), status.contains(QStringLiteral("reviewed"))},
                                 {QStringLiteral("unmaintained"), status.contains(QStringLiteral("unmaintained")) || status.contains(QStringLiteral("deprecated"))},
                                 {QStringLiteral("official"), p.value(QStringLiteral("firstParty")).toBool()},
                                 {QStringLiteral("installed"), here},
                                 {QStringLiteral("canSwitch"), here && !desktop},   // a desktop widget is on while it is installed
                                 {QStringLiteral("on"), here && (desktop || switches.value(id).toObject().value(QStringLiteral("enabled")).toBool())}};
    };
    QList<QJsonObject> listed;
    for (const QJsonValue &v : std::as_const(m_registry)) {
        const QJsonObject p = v.toObject();
        const QString id = p.value(QStringLiteral("id")).toString();
        // the ones for another app's own plugins never show up in the shell
        if (okId(id) && !p.contains(QStringLiteral("app")) && !plain(p.value(QStringLiteral("name")), 60).isEmpty() && ((fits(p, m_shellVersion) && needsOf(p).possible) || installed.contains(id)))
            listed << p;
    }
    std::stable_sort(listed.begin(), listed.end(), [](const QJsonObject &a, const QJsonObject &b) {
        return a.value(QStringLiteral("upvotes")).toInt() > b.value(QStringLiteral("upvotes")).toInt();
    });
    QStringList known;
    for (const QJsonObject &p : std::as_const(listed)) {
        const QString id = p.value(QStringLiteral("id")).toString();
        if (known.contains(id))
            continue;
        known << id;
        add(p, id);
    }
    for (auto it = installed.cbegin(); it != installed.cend(); ++it)   // put there by hand
        if (!known.contains(it.key()))
            add(it.value(), it.key());

    m_themes.clear();
    const bool custom = settings.value(QStringLiteral("currentThemeName")).toString() == QLatin1String("custom");
    const QString inUse = settings.value(QStringLiteral("customThemeFile")).toString();
    for (const QJsonValue &v : std::as_const(m_themeRegistry)) {
        const QJsonObject t = v.toObject();
        const QString id = t.value(QStringLiteral("id")).toString();
        QVariantMap dark = palette(t, QStringLiteral("dark")), light = palette(t, QStringLiteral("light"));
        if (!okId(id) || (dark.isEmpty() && light.isEmpty()))
            continue;
        const QString file = dms(QStringLiteral("themes/") + id + QStringLiteral("/theme.json"));
        m_themes << QVariantMap{{QStringLiteral("id"), id},
                                {QStringLiteral("name"), plain(t.value(QStringLiteral("name")), 60)},
                                {QStringLiteral("author"), plain(t.value(QStringLiteral("author")), 40)},
                                {QStringLiteral("description"), plain(t.value(QStringLiteral("description")), 300)},
                                {QStringLiteral("dark"), dark.isEmpty() ? light : dark},
                                {QStringLiteral("light"), light.isEmpty() ? dark : light},
                                {QStringLiteral("installed"), QFile::exists(file)},
                                {QStringLiteral("current"), custom && inUse == file}};
    }
    emit changed();
}

void Extras::look()
{
    if (m_state == QLatin1String("ready"))
        rebuild();
}

QVariantMap Extras::plugin(const QString &id) const
{
    for (const QVariant &v : m_plugins)
        if (v.toMap().value(QStringLiteral("id")).toString() == id)
            return v.toMap();
    return {};
}

void Extras::setWorking(const QString &id, bool removing)
{
    m_working = id;
    m_removing = removing;
    emit workingChanged();
}

void Extras::shell(const QStringList &call, std::function<void(int, const QString &)> done)
{
    m_cmd->ask(QStringLiteral("dms"), QStringList{QStringLiteral("ipc"), QStringLiteral("call")} + call, 15000, std::move(done));
}

void Extras::installPlugin(const QString &id)
{
    if (m_working.isEmpty())
        look();   // what it needs may have come or gone a moment ago
    const QVariantMap p = plugin(id);
    if (!m_working.isEmpty() || p.isEmpty() || p.value(QStringLiteral("installed")).toBool())
        return;
    setWorking(id);
    const QStringList brings = p.value(QStringLiteral("brings")).toStringList();
    m_brought.clear();
    if (brings.isEmpty()) {
        fetchPlugin(id);
        return;
    }
    m_packages.install(brings, [this, id, brings](bool ok) {
        if (ok) {
            m_brought = brings;
            fetchPlugin(id);
            return;
        }
        const QString name = plugin(id).value(QStringLiteral("name")).toString();
        setWorking({});
        rebuild();
        if (m_packages.cancelled && m_packages.cancelled())
            return;
        emit failed(QStringLiteral("%1 wasn't installed, because a program it needs couldn't be.").arg(name));
    });
}

// Into the bar, the control centre or the desktop, wherever it goes, or out of all of them.
void Extras::place(const QString &id, bool here)
{
    const std::optional<QJsonObject> file = readJsonObjectToChange(dms(QStringLiteral("settings.json")));
    if (!file)
        return;
    const QVariantMap p = plugin(id);
    const QStringList places = p.value(QStringLiteral("places")).toStringList();
    const PluginPlace where = places.contains(QStringLiteral("Desktop")) && !p.value(QStringLiteral("canSwitch")).toBool() ? PluginPlace::Desktop
        : places.contains(QStringLiteral("Bar")) ? PluginPlace::Bar
        : places.contains(QStringLiteral("Control centre")) ? PluginPlace::ControlCentre : PluginPlace::None;
    const QJsonObject now = here ? withPlugin(*file, id, p.value(QStringLiteral("name")).toString(), where) : withoutPlugin(*file, id);
    if (now != *file)
        writeJsonObject(dms(QStringLiteral("settings.json")), now);
}

void Extras::fetchPlugin(const QString &id)
{
    // it downloads the plugin's repository, and the registry the first time
    m_cmd->ask(QStringLiteral("dms"), {QStringLiteral("plugins"), QStringLiteral("install"), id}, 300000, [this, id](int code, const QString &) {
        const QString name = plugin(id).value(QStringLiteral("name")).toString();
        if (code != 0) {
            setWorking({});
            emit failed(QStringLiteral("%1 couldn't be installed. Check your internet connection and try again.").arg(name));
            return;
        }
        rebuild();
        shell({QStringLiteral("plugin-scan"), QStringLiteral("scan")}, [this, id](int, const QString &) { turnOn(id, 12); });
    });
}

// The shell takes a moment to find a new plugin; then it is switched on.
void Extras::turnOn(const QString &id, int triesLeft)
{
    shell({QStringLiteral("plugins"), QStringLiteral("enable"), id}, [this, id, triesLeft](int code, const QString &said) {
        const QString name = plugin(id).value(QStringLiteral("name")).toString();
        if (code == 0 && said.startsWith(QLatin1String("PLUGIN_NOT_FOUND")) && triesLeft > 0) {
            QTimer::singleShot(m_retryDelay, this, [this, id, triesLeft] { turnOn(id, triesLeft - 1); });
            return;
        }
        if (code == 0 && said.startsWith(QLatin1String("PLUGIN_ENABLE_SUCCESS"))) {
            checkOn(id, 5);
            return;
        }
        setWorking({});
        rebuild();
        emit failed(QStringLiteral("%1 is installed, but it couldn't be turned on.").arg(name));
    });
}

// The shell says yes before a plugin's own check at start has run: it is on once it is loaded.
void Extras::checkOn(const QString &id, int triesLeft)
{
    shell({QStringLiteral("plugins"), QStringLiteral("status"), id}, [this, id, triesLeft](int code, const QString &said) {
        // no answer, or a plugin the shell doesn't know, is not on either
        const bool on = code == 0 && said.trimmed() == QLatin1String("loaded");
        if (!on && triesLeft > 0) {
            QTimer::singleShot(m_retryDelay, this, [this, id, triesLeft] { checkOn(id, triesLeft - 1); });
            return;
        }
        const QString name = plugin(id).value(QStringLiteral("name")).toString();
        setWorking({});
        rebuild();
        if (!on) {
            emit failed(QStringLiteral("%1 is installed, but it couldn't be turned on.").arg(name));
            return;
        }
        place(id, true);
        const QStringList brought = std::exchange(m_brought, {});
        emit done(brought.isEmpty() ? QStringLiteral("%1 is on").arg(name)
                                    : QStringLiteral("%1 is on. Added with it: %2").arg(name, brought.join(QStringLiteral(", "))));
    });
}

void Extras::setPluginOn(const QString &id, bool on)
{
    const QVariantMap p = plugin(id);
    if (!m_working.isEmpty() || !p.value(QStringLiteral("canSwitch")).toBool())
        return;
    setWorking(id);
    m_brought.clear();
    if (on) {
        turnOn(id, 2);
        return;
    }
    shell({QStringLiteral("plugins"), QStringLiteral("disable"), id}, [this, name = p.value(QStringLiteral("name")).toString()](int code, const QString &said) {
        setWorking({});
        rebuild();
        if (code != 0 || !said.startsWith(QLatin1String("PLUGIN_DISABLE_SUCCESS")))
            emit failed(QStringLiteral("%1 couldn't be turned off.").arg(name));
    });
}

void Extras::removePlugin(const QString &id)
{
    if (m_working.isEmpty())
        look();
    const QVariantMap p = plugin(id);
    if (!m_working.isEmpty() || !p.value(QStringLiteral("installed")).toBool())
        return;
    setWorking(id, true);
    // off first, so the shell lets go of it; whatever it answers, the plugin goes
    shell({QStringLiteral("plugins"), QStringLiteral("disable"), id}, [this, id, on = p.value(QStringLiteral("on")).toBool(), name = p.value(QStringLiteral("name")).toString(),
                                                                                    takes = p.value(QStringLiteral("takes")).toStringList()](int, const QString &) {
        m_cmd->ask(QStringLiteral("dms"), {QStringLiteral("plugins"), QStringLiteral("uninstall"), id}, 120000, [this, id, on, name, takes](int code, const QString &) {
            if (code == 0)
                place(id, false);
            else if (on)
                shell({QStringLiteral("plugins"), QStringLiteral("enable"), id}, [](int, const QString &) {});   // still there: as it was
            shell({QStringLiteral("plugin-scan"), QStringLiteral("scan")}, [](int, const QString &) {});
            const auto end = [this, name, code](const QStringList &gone) {
                setWorking({});
                rebuild();
                if (code != 0)
                    emit failed(QStringLiteral("%1 couldn't be removed.").arg(name));
                else
                    emit done(gone.isEmpty() ? QStringLiteral("%1 was removed").arg(name)
                                             : QStringLiteral("%1 was removed. Removed with it: %2").arg(name, gone.join(QStringLiteral(", "))));
            };
            // the programs that came with it, now that nothing here uses them
            if (code == 0 && !takes.isEmpty() && m_packages.remove)
                m_packages.remove(takes, end);
            else
                end({});
        });
    });
}

// As Dux Shell does it: the theme's registry entry in a folder of its own, and settings.json naming it.
void Extras::useTheme(const QString &id)
{
    QJsonObject theme;
    for (const QJsonValue &v : std::as_const(m_themeRegistry))
        if (v.toObject().value(QStringLiteral("id")).toString() == id)
            theme = v.toObject();
    if (theme.isEmpty() || !okId(id))
        return;
    const QString name = plain(theme.value(QStringLiteral("name")), 60);
    const QString dir = dms(QStringLiteral("themes/") + id), file = dir + QStringLiteral("/theme.json");
    const QString notSaved = QStringLiteral("%1 couldn't be saved, so your colours are as they were.").arg(name);
    if (!QFile::exists(file) && (!QDir().mkpath(dir) || !writeJsonObject(file, theme))) {
        emit failed(notSaved);
        return;
    }
    std::optional<QJsonObject> settings = readJsonObjectToChange(dms(QStringLiteral("settings.json")));
    if (!settings) {
        emit failed(QStringLiteral("Your desktop settings file can't be read, so it was left as it is."));
        return;
    }
    settings->insert(QStringLiteral("currentThemeName"), QStringLiteral("custom"));
    settings->insert(QStringLiteral("currentThemeCategory"), QStringLiteral("registry"));
    settings->insert(QStringLiteral("customThemeFile"), file);
    if (!writeJsonObject(dms(QStringLiteral("settings.json")), *settings)) {
        emit failed(notSaved);
        return;
    }
    rebuild();
    emit done(QStringLiteral("%1 colours applied").arg(name));
}

void Extras::removeTheme(const QString &id)
{
    if (!okId(id) || !QFileInfo(dms(QStringLiteral("themes/") + id)).isDir() || m_leaving.contains(id))
        return;
    QString name = id;
    bool current = false;
    for (const QVariant &v : std::as_const(m_themes)) {
        const QVariantMap t = v.toMap();
        if (t.value(QStringLiteral("id")).toString() != id)
            continue;
        name = t.value(QStringLiteral("name")).toString();
        current = t.value(QStringLiteral("current")).toBool();
    }
    if (!current) {
        deleteTheme(id, name);
        return;
    }
    // the desktop never keeps colours that are gone, and says it can't read them when their file goes first
    m_desktop->applyTheme(QStringLiteral("roninos"));
    rebuild();
    m_leaving.insert(id);
    QTimer::singleShot(m_letGoDelay, this, [this, id, name] {
        m_leaving.remove(id);
        if (!themeInUse(id))
            deleteTheme(id, name);   // else it was chosen again
    });
}

bool Extras::themeInUse(const QString &id) const
{
    return readJsonObject(dms(QStringLiteral("settings.json"))).value(QStringLiteral("customThemeFile")).toString()
        == dms(QStringLiteral("themes/") + id + QStringLiteral("/theme.json"));
}

bool Extras::deleteThemeFolder(const QString &id) const
{
    const QString dir = dms(QStringLiteral("themes/") + id);
    return QFileInfo(dir).isSymLink() ? QFile::remove(dir) : QDir(dir).removeRecursively();
}

void Extras::deleteTheme(const QString &id, const QString &name)
{
    const bool gone = deleteThemeFolder(id);
    rebuild();
    if (gone)
        emit done(QStringLiteral("%1 was removed").arg(name));
    else
        emit failed(QStringLiteral("%1 couldn't be removed.").arg(name));
}
