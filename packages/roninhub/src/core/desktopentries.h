#pragma once
#include <QList>
#include <QString>
#include <QStringList>

// An app's .desktop file, as far as Settings needs it.
struct DesktopEntry {
    QString id;  // file name without .desktop
    QString name, icon, exec;
    QStringList mimeTypes, categories;
};

// Apps the user can see, from <dir>/applications of each data dir; the first one found per id wins.
QList<DesktopEntry> installedApps(const QStringList &dataDirs);
// The file of an icon named in a desktop file (a theme name or a path); empty when none is found.
QString iconFile(const QString &icon, const QStringList &dataDirs);
// Reads one file's [Desktop Entry] group (no NoDisplay/Hidden filtering).
DesktopEntry readDesktopEntry(const QString &path);
