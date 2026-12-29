#pragma once
#include <QHash>
#include <QSet>
#include <QString>

// package -> version for every package that is installed, one kept at its version (apt-mark hold) too.
QHash<QString, QString> installedDebs(const QString &statusFile);

// The same packages by name and architecture as apt says them: "vkbasalt" the PC's own, "vkbasalt:i386" another.
QSet<QString> installedByArch(const QString &statusFile);

// The installed ones the person keeps at their version (apt-mark hold), named the same way.
QSet<QString> heldByArch(const QString &statusFile);

// Every package dpkg has on the system: installed, but also unpacked, half configured or half
// installed (dpkg stopped on it). Not one with only its configuration files left (rc).
QSet<QString> presentDebs(const QString &statusFile);

// The packages RoninHub never removes, and the apps RoninOS preinstalls: the lists the package installs.
QSet<QString> protectedPackageList();
QSet<QString> preinstalledPackageList();

// Installed packages RoninOS makes (by their maintainer).
QSet<QString> roninosPackages(const QString &statusFile);

// An installed package's fields, folded lines joined; empty when it isn't installed.
QHash<QString, QString> installedFields(const QString &statusFile, const QString &package);

// Installed packages that are Essential or have Priority required or important.
QSet<QString> importantInstalledPackages(const QString &statusFile);
