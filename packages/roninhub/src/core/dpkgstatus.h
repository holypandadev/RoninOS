#pragma once
#include <QHash>
#include <QSet>
#include <QString>

// package -> version for every package dpkg reports as "install ok installed".
QHash<QString, QString> installedDebs(const QString &statusFile);

// Every package dpkg has on the system: installed, but also unpacked, half configured or half
// installed (dpkg stopped on it). Not one with only its configuration files left (rc).
QSet<QString> presentDebs(const QString &statusFile);

// Installed packages that are Essential or have Priority required or important.
QSet<QString> importantInstalledPackages(const QString &statusFile);
