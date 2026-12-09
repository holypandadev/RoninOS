#pragma once
#include <QHash>
#include <QSet>
#include <QString>

// package -> version for every package dpkg reports as "install ok installed".
QHash<QString, QString> installedDebs(const QString &statusFile);

// Installed packages that are Essential or have Priority required or important.
QSet<QString> importantInstalledPackages(const QString &statusFile);
