#pragma once
#include <QHash>
#include <QSet>
#include <QString>

// package -> version for every package dpkg reports as "install ok installed".
QHash<QString, QString> installedDebs(const QString &statusFile);

// Every package dpkg has anything of: installed, but also unpacked, half configured or half
// installed (dpkg stopped on it), or only its configuration files left.
QSet<QString> presentDebs(const QString &statusFile);

// Installed packages that are Essential or have Priority required or important.
QSet<QString> importantInstalledPackages(const QString &statusFile);
