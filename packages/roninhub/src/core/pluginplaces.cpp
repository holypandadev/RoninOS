#include "pluginplaces.h"

#include <QDir>
#include <QJsonArray>
#include <functional>

#include "jsonfile.h"

namespace {
const QString kBars = QStringLiteral("barConfigs"), kIsland = QStringLiteral("islandHomeLayout"), kRight = QStringLiteral("rightWidgets"),
              kCentre = QStringLiteral("controlCenterWidgets"), kDesktop = QStringLiteral("desktopWidgetInstances");
const QStringList kSections{QStringLiteral("leftWidgets"), QStringLiteral("centerWidgets"), kRight, kIsland};

// an entry is an id, or an object with one; "id:variant" is one of a plugin's several widgets
QString idOf(const QJsonValue &entry)
{
    return (entry.isString() ? entry.toString() : entry.toObject().value(QStringLiteral("id")).toString()).section(QLatin1Char(':'), 0, 0);
}
QJsonArray without(const QJsonArray &list, const std::function<bool(const QJsonValue &)> &gone)
{
    QJsonArray out;
    for (const QJsonValue &v : list)
        if (!gone(v))
            out << v;
    return out;
}
} // namespace

QSet<QString> installedPluginIds(const QString &home)
{
    QSet<QString> ids;
    const QDir dir(home + QStringLiteral("/.config/dms/plugins"));
    for (const QString &name : dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot))
        if (const QString id = readJsonObject(dir.filePath(name + QStringLiteral("/plugin.json"))).value(QStringLiteral("id")).toString(); !id.isEmpty())
            ids.insert(id);
    return ids;
}

QStringList pluginsInBar(const QJsonObject &settings, const QSet<QString> &ids)
{
    QStringList out;
    for (const QJsonValue &bar : settings.value(kBars).toArray())
        for (const QString &section : kSections)
            for (const QJsonValue &entry : bar.toObject().value(section).toArray())
                if (ids.contains(idOf(entry)) && !out.contains(idOf(entry)))
                    out << idOf(entry);
    return out;
}

QJsonObject withoutBarPlugins(const QJsonObject &settings, const QSet<QString> &ids)
{
    if (pluginsInBar(settings, ids).isEmpty())
        return settings;
    QJsonObject out = settings;
    QJsonArray bars;
    for (const QJsonValue &v : settings.value(kBars).toArray()) {
        QJsonObject bar = v.toObject();
        for (const QString &section : kSections)
            if (bar.contains(section))
                bar.insert(section, without(bar.value(section).toArray(), [&ids](const QJsonValue &e) { return ids.contains(idOf(e)); }));
        bars << bar;
    }
    out.insert(kBars, bars);
    return out;
}

bool barShown(const QJsonObject &settings)
{
    for (const QJsonValue &bar : settings.value(kBars).toArray())
        if (bar.toObject().value(QStringLiteral("enabled")).toBool(true))
            return true;
    return false;
}

QJsonObject withPlugin(QJsonObject settings, const QString &id, const QString &name, PluginPlace place)
{
    const auto has = [&settings](const QString &list, const QString &key, const QString &want) {
        const QJsonArray all = settings.value(list).toArray();
        return std::any_of(all.begin(), all.end(), [&](const QJsonValue &v) { return v.toObject().value(key).toString() == want; });
    };
    if (place == PluginPlace::Bar && pluginsInBar(settings, {id}).isEmpty()) {
        QJsonArray bars = settings.value(kBars).toArray();
        qsizetype at = 0;   // the first bar shown
        while (at < bars.size() && !bars.at(at).toObject().value(QStringLiteral("enabled")).toBool(true))
            ++at;
        if (at == bars.size())
            at = 0;
        if (bars.isEmpty())
            return settings;
        QJsonObject bar = bars.at(at).toObject();
        const QJsonObject entry{{QStringLiteral("id"), id}, {QStringLiteral("enabled"), true}};
        // an island has one list; a bar, its right side, before what is always at the end
        const bool island = bar.value(QStringLiteral("island")).toBool() && bar.value(kIsland).isArray();
        QJsonArray list = bar.value(island ? kIsland : kRight).toArray();
        if (island)
            list.append(entry);
        else
            list.prepend(entry);
        bar.insert(island ? kIsland : kRight, list);
        bars.replace(at, bar);
        settings.insert(kBars, bars);
    } else if (place == PluginPlace::ControlCentre && settings.value(kCentre).isArray() && !has(kCentre, QStringLiteral("id"), QStringLiteral("plugin_") + id)) {
        QJsonArray list = settings.value(kCentre).toArray();
        list.append(QJsonObject{{QStringLiteral("id"), QString(QStringLiteral("plugin_") + id)}, {QStringLiteral("enabled"), true},
                                {QStringLiteral("w"), 2}, {QStringLiteral("h"), 1}});
        settings.insert(kCentre, list);
    } else if (place == PluginPlace::Desktop && !has(kDesktop, QStringLiteral("widgetType"), id)) {
        QJsonArray list = settings.value(kDesktop).toArray();
        list.append(QJsonObject{{QStringLiteral("id"), QString(QStringLiteral("dw_roninhub_") + id)}, {QStringLiteral("widgetType"), id},
                                {QStringLiteral("name"), name}, {QStringLiteral("enabled"), true}, {QStringLiteral("config"), QJsonObject()}});
        settings.insert(kDesktop, list);
    }
    return settings;
}

QJsonObject withoutPlugin(const QJsonObject &settings, const QString &id)
{
    QJsonObject out = withoutBarPlugins(settings, {id});
    if (out.contains(kCentre))
        out.insert(kCentre, without(out.value(kCentre).toArray(), [&id](const QJsonValue &v) { return idOf(v) == QStringLiteral("plugin_") + id; }));
    if (out.contains(kDesktop))
        out.insert(kDesktop, without(out.value(kDesktop).toArray(), [&id](const QJsonValue &v) { return v.toObject().value(QStringLiteral("widgetType")).toString() == id; }));
    return out;
}
