#pragma once
#include <QHash>
#include <QSet>
#include <QString>
#include <QStringList>
#include <functional>

// The programs a plugin asks for, as its author wrote them ("jq", "docker or podman", "python >= 3.10"),
// and the Debian package each one is in. The list is the package's own file, written only by root: the
// helper installs what is on it and nothing else for a plugin.
inline constexpr char kPluginNeedsFile[] = "/usr/share/roninhub/plugin-needs.json";
QHash<QString, QString> pluginNeedPackages(const QString &file);
QHash<QString, QString> pluginNeedPackages();   // for the window: RONINHUB_PLUGIN_NEEDS or that file

struct PluginNeeds {
    bool possible = true;       // false: it needs something RoninOS can't bring, and this PC doesn't have it
    QStringList packages;       // what to install with it
};
PluginNeeds pluginNeeds(const QStringList &needs, const QHash<QString, QString> &packages, const QSet<QString> &installed,
                        const std::function<bool(const QString &)> &hasProgram);
