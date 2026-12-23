#include "pcsettings.h"
#include "commands.h"
#include "desktopentries.h"
#include "backends.h"
#include "job.h"
#include "jsonfile.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QSaveFile>

namespace {
// Apps that can start straight into the tray, and the argument that does it.
const QHash<QString, QString> &trayArguments()
{
    static const QHash<QString, QString> args = {
        {QStringLiteral("com.discordapp.Discord"), QStringLiteral("--start-minimized")},
        {QStringLiteral("discord"), QStringLiteral("--start-minimized")},
        {QStringLiteral("com.valvesoftware.Steam"), QStringLiteral("-silent")},
        {QStringLiteral("steam"), QStringLiteral("-silent")},
        {QStringLiteral("org.telegram.desktop"), QStringLiteral("-startintray")},
    };
    return args;
}

// Exec without field codes (%U, %f…) and Flatpak's @@ markers: nothing is passed at login.
QString plainExec(const QString &exec)
{
    QStringList kept;
    for (const QString &part : exec.split(QLatin1Char(' '), Qt::SkipEmptyParts)) {
        if (part.size() == 2 && part.startsWith(QLatin1Char('%')))
            continue;
        if (part == QLatin1String("@@") || part == QLatin1String("@@u"))
            continue;
        kept << part;
    }
    return kept.join(QLatin1Char(' '));
}

QString readText(const QString &path)
{
    QFile f(path);
    return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
}

// Said when a change could not be written: the confirmation shown first is replaced by it.
const QString kNotSaved = QStringLiteral("That change couldn't be saved, so your settings are as they were.");

bool writeText(const QString &path, const QString &text)
{
    QDir().mkpath(QFileInfo(path).absolutePath());
    QSaveFile f(path);
    if (!f.open(QIODevice::WriteOnly))
        return false;
    f.write(text.toUtf8());
    return f.commit();
}

// Sets (or, with an empty value, removes) a key in a desktop file's [Desktop Entry] group,
// keeping every other line as it was.
QString withKey(const QString &text, const QString &key, const QString &value)
{
    QStringList lines = text.split(QLatin1Char('\n'));
    bool inMain = false, done = false;
    qsizetype mainEnd = -1;
    for (qsizetype i = 0; i < lines.size(); ++i) {
        const QString t = lines.at(i).trimmed();
        if (t.startsWith(QLatin1Char('['))) {
            if (inMain && mainEnd < 0)
                mainEnd = i;
            inMain = t == QLatin1String("[Desktop Entry]");
            continue;
        }
        if (inMain && t.section(QLatin1Char('='), 0, 0).trimmed() == key && t.contains(QLatin1Char('='))) {
            if (value.isEmpty())
                lines.removeAt(i--);
            else
                lines[i] = key + QLatin1Char('=') + value;
            done = true;
        }
    }
    if (!done && !value.isEmpty()) {
        if (mainEnd < 0) {
            mainEnd = lines.size();
            while (mainEnd > 0 && lines.at(mainEnd - 1).trimmed().isEmpty())
                --mainEnd;
        }
        lines.insert(mainEnd, key + QLatin1Char('=') + value);
    }
    return lines.join(QLatin1Char('\n'));
}
}  // namespace

PcSettings::PcSettings(ICommands *cmd, const QString &home, const QStringList &dataDirs, QObject *parent)
    : QObject(parent), m_cmd(cmd), m_home(home), m_dataDirs(dataDirs)
{
}

QString PcSettings::autostartDir() const { return m_home + QStringLiteral("/.config/autostart"); }

QVariantList PcSettings::startupApps() const
{
    QHash<QString, DesktopEntry> apps;
    for (const DesktopEntry &e : installedApps(m_dataDirs))
        apps.insert(e.id, e);
    QVariantList out;
    for (const QFileInfo &fi : QDir(autostartDir()).entryInfoList({QStringLiteral("*.desktop")}, QDir::Files, QDir::Name)) {
        const QString text = readText(fi.filePath());
        const DesktopEntry own = readDesktopEntry(fi.filePath());
        const DesktopEntry app = apps.value(own.id);
        const QString arg = trayArguments().value(own.id);
        out << QVariantMap{
            {QStringLiteral("id"), own.id},
            {QStringLiteral("name"), own.name.isEmpty() ? (app.name.isEmpty() ? own.id : app.name) : own.name},
            {QStringLiteral("icon"), iconFile(own.icon.isEmpty() ? app.icon : own.icon, m_dataDirs)},
            {QStringLiteral("enabled"), !text.contains(QStringLiteral("\nHidden=true"))},
            {QStringLiteral("hidden"), !arg.isEmpty() && own.exec.endsWith(QLatin1Char(' ') + arg)},
        };
    }
    return out;
}

QVariantList PcSettings::installed() const
{
    QList<DesktopEntry> apps = installedApps(m_dataDirs);
    std::sort(apps.begin(), apps.end(), [](const DesktopEntry &a, const DesktopEntry &b) {
        return a.name.localeAwareCompare(b.name) < 0;
    });
    QVariantList out;
    for (const DesktopEntry &e : apps)
        out << QVariantMap{{QStringLiteral("id"), e.id}, {QStringLiteral("name"), e.name}, {QStringLiteral("icon"), iconFile(e.icon, m_dataDirs)}};
    return out;
}

// An app installed or removed since, or a setting changed in Dux Shell's own window.
void PcSettings::refresh()
{
    QVariantList now{QVariant(startupApps()), QVariant(installed()), QVariant(defaultApps()), notifyUpdates(), lockMinutes(), autologin()};
    if (now == m_shown)
        return;
    m_shown = std::move(now);
    emit changed();
}

void PcSettings::addStartupApp(const QString &id)
{
    for (const DesktopEntry &e : installedApps(m_dataDirs)) {
        if (e.id != id)
            continue;
        QString exec = plainExec(e.exec);
        const QString arg = trayArguments().value(id);
        if (!arg.isEmpty())
            exec += QLatin1Char(' ') + arg;
        QString text = QStringLiteral("[Desktop Entry]\nType=Application\n");
        text += QStringLiteral("Name=") + e.name + QLatin1Char('\n');
        if (!e.icon.isEmpty())
            text += QStringLiteral("Icon=") + e.icon + QLatin1Char('\n');
        text += QStringLiteral("Exec=") + exec + QStringLiteral("\nX-RoninHub=true\n");
        if (!writeText(autostartDir() + QLatin1Char('/') + id + QStringLiteral(".desktop"), text)) {
            emit failed(kNotSaved);
            return;
        }
        emit changed();
        return;
    }
}

void PcSettings::setStartupEnabled(const QString &id, bool on)
{
    const QString path = autostartDir() + QLatin1Char('/') + id + QStringLiteral(".desktop");
    if (!QFile::exists(path))
        return;
    if (!writeText(path, withKey(readText(path), QStringLiteral("Hidden"), on ? QString() : QStringLiteral("true")))) {
        emit failed(kNotSaved);
        return;
    }
    emit changed();
}

namespace {
struct Kind {
    QString category, label;
    QStringList types;  // empty: the terminal, chosen by category instead
};

const QList<Kind> &kinds()
{
    static const QList<Kind> list = {
        {QStringLiteral("browser"), QStringLiteral("Web browser"),
         {QStringLiteral("x-scheme-handler/http"), QStringLiteral("x-scheme-handler/https"), QStringLiteral("text/html")}},
        {QStringLiteral("files"), QStringLiteral("File explorer"), {QStringLiteral("inode/directory")}},
        {QStringLiteral("terminal"), QStringLiteral("Terminal"), {}},
        {QStringLiteral("text"), QStringLiteral("Text editor"), {QStringLiteral("text/plain")}},
        {QStringLiteral("documents"), QStringLiteral("Document viewer"),
         {QStringLiteral("application/pdf"), QStringLiteral("application/epub+zip"), QStringLiteral("image/vnd.djvu")}},
        {QStringLiteral("archives"), QStringLiteral("Archive manager"),
         {QStringLiteral("application/zip"), QStringLiteral("application/x-7z-compressed"), QStringLiteral("application/vnd.rar"),
          QStringLiteral("application/x-tar"), QStringLiteral("application/x-compressed-tar"),
          QStringLiteral("application/x-xz-compressed-tar")}},
        {QStringLiteral("videos"), QStringLiteral("Videos"),
         {QStringLiteral("video/mp4"), QStringLiteral("video/x-matroska"), QStringLiteral("video/webm"), QStringLiteral("video/quicktime")}},
        {QStringLiteral("images"), QStringLiteral("Images"),
         {QStringLiteral("image/png"), QStringLiteral("image/jpeg"), QStringLiteral("image/webp"), QStringLiteral("image/gif")}},
        {QStringLiteral("music"), QStringLiteral("Music"),
         {QStringLiteral("audio/mpeg"), QStringLiteral("audio/flac"), QStringLiteral("audio/ogg"), QStringLiteral("audio/x-wav")}},
    };
    return list;
}

const QString kDefaults = QStringLiteral("[Default Applications]");

QString stripDesktop(QString id)
{
    if (id.endsWith(QLatin1String(".desktop")))
        id.chop(8);
    return id;
}

// The app a mimeapps.list makes the default for `type`, without ".desktop"; empty when none.
QString defaultIn(const QString &text, const QString &type)
{
    bool inDefaults = false;
    for (const QString &raw : text.split(QLatin1Char('\n'))) {
        const QString line = raw.trimmed();
        if (line.startsWith(QLatin1Char('['))) {
            inDefaults = line == kDefaults;
            continue;
        }
        if (inDefaults && line.startsWith(type + QLatin1Char('=')))
            return stripDesktop(line.mid(type.size() + 1).section(QLatin1Char(';'), 0, 0).trimmed());
    }
    return {};
}

// mimeapps.list with `types` defaulting to `id`; every other line kept.
QString withDefaults(const QString &text, const QStringList &types, const QString &id)
{
    QStringList lines = text.isEmpty() ? QStringList() : text.split(QLatin1Char('\n'));
    while (!lines.isEmpty() && lines.last().trimmed().isEmpty())
        lines.removeLast();
    qsizetype start = -1, end = lines.size();
    for (qsizetype i = 0; i < lines.size(); ++i) {
        const QString t = lines.at(i).trimmed();
        if (!t.startsWith(QLatin1Char('[')))
            continue;
        if (start >= 0) {
            end = i;
            break;
        }
        if (t == kDefaults)
            start = i;
    }
    if (start < 0) {
        if (!lines.isEmpty())
            lines << QString();
        lines << kDefaults;
        start = lines.size() - 1;
        end = lines.size();
    }
    for (qsizetype i = end - 1; i > start; --i)
        if (types.contains(lines.at(i).trimmed().section(QLatin1Char('='), 0, 0)))
            lines.removeAt(i), --end;
    while (end > start + 1 && lines.at(end - 1).trimmed().isEmpty())
        --end;
    QStringList fresh;
    for (const QString &type : types)
        fresh << type + QLatin1Char('=') + id + QStringLiteral(".desktop");
    for (qsizetype i = 0; i < fresh.size(); ++i)
        lines.insert(end + i, fresh.at(i));
    return lines.join(QLatin1Char('\n')) + QLatin1Char('\n');
}

QString firstTerminal(const QString &text)
{
    for (const QString &raw : text.split(QLatin1Char('\n'))) {
        const QString line = raw.trimmed();
        if (!line.isEmpty() && !line.startsWith(QLatin1Char('#')))
            return stripDesktop(line);
    }
    return {};
}
}  // namespace

QString PcSettings::userConfig(const QString &file) const { return m_home + QStringLiteral("/.config/") + file; }

QStringList PcSettings::mimeLists() const
{
    QStringList lists{userConfig(QStringLiteral("mimeapps.list"))};
    for (const QString &dir : m_systemConfigDirs)
        lists << dir + QStringLiteral("/mimeapps.list");
    for (const QString &dir : m_dataDirs)
        lists << dir + QStringLiteral("/applications/mimeapps.list");
    return lists;
}

QVariantList PcSettings::defaultApps() const
{
    QList<DesktopEntry> apps = installedApps(m_dataDirs);
    std::sort(apps.begin(), apps.end(), [](const DesktopEntry &a, const DesktopEntry &b) {
        return a.name.localeAwareCompare(b.name) < 0;
    });
    QStringList listTexts;
    for (const QString &path : mimeLists())
        listTexts << readText(path);
    QVariantList out;
    for (const Kind &k : kinds()) {
        QVariantList candidates;
        for (const DesktopEntry &e : std::as_const(apps)) {
            const bool fits = k.types.isEmpty()
                ? e.categories.contains(QLatin1String("TerminalEmulator"))
                : std::any_of(k.types.begin(), k.types.end(), [&](const QString &t) { return e.mimeTypes.contains(t); });
            if (fits)
                candidates << QVariantMap{{QStringLiteral("id"), e.id}, {QStringLiteral("name"), e.name}, {QStringLiteral("icon"), iconFile(e.icon, m_dataDirs)}};
        }
        QString current;
        if (k.types.isEmpty()) {
            current = firstTerminal(readText(userConfig(QStringLiteral("xdg-terminals.list"))));
            for (qsizetype i = 0; current.isEmpty() && i < m_systemConfigDirs.size(); ++i)
                current = firstTerminal(readText(m_systemConfigDirs.at(i) + QStringLiteral("/xdg-terminals.list")));
        } else {
            for (qsizetype i = 0; current.isEmpty() && i < listTexts.size(); ++i)
                current = defaultIn(listTexts.at(i), k.types.first());
        }
        out << QVariantMap{{QStringLiteral("category"), k.category},
                           {QStringLiteral("label"), k.label},
                           {QStringLiteral("current"), current},
                           {QStringLiteral("candidates"), candidates}};
    }
    return out;
}

void PcSettings::setDefaultApp(const QString &category, const QString &id)
{
    for (const Kind &k : kinds()) {
        if (k.category != category)
            continue;
        if (k.types.isEmpty()) {
            // xdg-terminal-exec takes the first line; the rest of the user's list stays below it.
            const QString path = userConfig(QStringLiteral("xdg-terminals.list"));
            QStringList lines{id + QStringLiteral(".desktop")};
            for (const QString &line : readText(path).split(QLatin1Char('\n')))
                if (!line.trimmed().isEmpty() && stripDesktop(line.trimmed()) != id)
                    lines << line;
            if (!writeText(path, lines.join(QLatin1Char('\n')) + QLatin1Char('\n'))) {
                emit failed(kNotSaved);
                return;
            }
        } else {
            const QString path = userConfig(QStringLiteral("mimeapps.list"));
            if (!writeText(path, withDefaults(readText(path), k.types, id))) {
                emit failed(kNotSaved);
                return;
            }
        }
        emit changed();
        return;
    }
}

namespace {
const QString kUpdateWidget = QStringLiteral("barConfigs/default/rightWidgets/systemUpdate/enabled");
const QList<int> kLockChoices = {0, 1, 5, 10, 15, 30};
}  // namespace

QString PcSettings::dmsSettings() const { return userConfig(QStringLiteral("dms/settings.json")); }

// The update note in the top bar: Dux Shell's systemUpdate widget.
bool PcSettings::notifyUpdates() const
{
    const QJsonValue v = jsonValueAt(readJsonObject(dmsSettings()), kUpdateWidget.split(QLatin1Char('/')));
    return v.isUndefined() || v.toBool();
}

void PcSettings::setNotifyUpdates(bool on)
{
    const std::optional<QJsonObject> file = readJsonObjectToChange(dmsSettings());
    if (!file) {
        emit failed(QStringLiteral("Your desktop settings file can't be read, so it was left as it is."));
        return;
    }
    const QJsonObject settings = *file;
    if (jsonValueAt(settings, kUpdateWidget.split(QLatin1Char('/'))).isUndefined() && on)
        return;  // no widget to show; nothing to change
    if (!writeJsonObject(dmsSettings(), withJsonValue(settings, kUpdateWidget.split(QLatin1Char('/')), on).toObject())) {
        emit failed(kNotSaved);
        return;
    }
    emit changed();
}

int PcSettings::lockMinutes() const
{
    return readJsonObject(dmsSettings()).value(QStringLiteral("acLockTimeout")).toInt() / 60;
}

void PcSettings::setLockMinutes(int minutes)
{
    if (!kLockChoices.contains(minutes))
        return;
    const std::optional<QJsonObject> file = readJsonObjectToChange(dmsSettings());
    if (!file) {
        emit failed(QStringLiteral("Your desktop settings file can't be read, so it was left as it is."));
        return;
    }
    QJsonObject settings = *file;
    settings.insert(QStringLiteral("acLockTimeout"), minutes * 60);
    settings.insert(QStringLiteral("batteryLockTimeout"), minutes * 60);
    if (!writeJsonObject(dmsSettings(), settings)) {
        emit failed(kNotSaved);
        return;
    }
    emit changed();
}

// greetd's [initial_session] logs its user in at boot without the password.
bool PcSettings::autologin() const
{
    bool inInitial = false;
    for (const QString &raw : readText(m_greetd).split(QLatin1Char('\n'))) {
        const QString line = raw.trimmed();
        if (line.startsWith(QLatin1Char('['))) {
            inInitial = line == QLatin1String("[initial_session]");
            continue;
        }
        if (inInitial && line.section(QLatin1Char('='), 0, 0).trimmed() == QLatin1String("user"))
            return line.section(QLatin1Char('='), 1).trimmed() == QLatin1Char('"') + m_user + QLatin1Char('"');
    }
    return false;
}

void PcSettings::setAutologin(bool on)
{
    if (!m_debs)
        return;
    Job *job = m_debs->setAutologin(on);
    if (!job)
        return;
    connect(job, &Job::finished, this, [this, job](bool ok, const QString &message) {
        job->deleteLater();
        if (!ok && !message.isEmpty())
            emit failed(message);
        emit changed();
    });
}

void PcSettings::openSystemSettings()
{
    m_cmd->start(QStringLiteral("dms"), {QStringLiteral("ipc"), QStringLiteral("call"), QStringLiteral("settings"), QStringLiteral("open")});
}
