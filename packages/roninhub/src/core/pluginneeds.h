#pragma once
#include <QHash>
#include <QSet>
#include <QString>
#include <QStringList>
#include <functional>

// The programs a plugin asks for, as its author wrote them ("jq", "docker or podman", "python >= 3.10"),
// and the package of RoninHub's list (extrapackages.h) each one is in.
QHash<QString, QString> pluginNeedPackages();

struct PluginNeeds {
    bool possible = true;       // false: it needs something RoninOS can't bring, and this PC doesn't have it
    QStringList packages;       // what to install with it
};
// Every package a plugin may use, optional ones and each side of an "or" too: what must stay while it is installed.
QSet<QString> pluginUses(const QStringList &needs, const QHash<QString, QString> &packages);
PluginNeeds pluginNeeds(const QStringList &needs, const QHash<QString, QString> &packages, const QSet<QString> &installed,
                        const std::function<bool(const QString &)> &hasProgram);
