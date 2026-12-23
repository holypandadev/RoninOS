#pragma once
#include <QJsonObject>
#include <QSet>
#include <QString>
#include <QStringList>

// Where Dux Shell's settings.json shows a plugin: a bar, the control centre or the desktop. Installing
// one puts it there, so nobody has to find it in Dux Shell's own Settings.
QSet<QString> installedPluginIds(const QString &home);

enum class PluginPlace { None, Bar, ControlCentre, Desktop };
QJsonObject withPlugin(QJsonObject settings, const QString &id, const QString &name, PluginPlace place);   // once, however often it is asked for
QJsonObject withoutPlugin(const QJsonObject &settings, const QString &id);        // from everywhere
bool barShown(const QJsonObject &settings);

// A look replaces the whole bar: the plugins in it go into the new one. And a look is still the
// one in use with plugins in its bar.
QStringList pluginsInBar(const QJsonObject &settings, const QSet<QString> &ids);
QJsonObject withoutBarPlugins(const QJsonObject &settings, const QSet<QString> &ids);
