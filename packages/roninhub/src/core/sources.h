#pragma once
#include <QMap>
#include <QStringList>

struct CatalogDirs {
    QStringList flatpak;  // one prepared catalogue directory per Flatpak remote
    QStringList roninos;  // the RoninOS repo's catalogue
};

// *Components-<arch>.yml(.gz) files in the apt lists directory that belong to a source whose
// Release file says "Origin: RoninOS" and is signed with RoninOS's key (RONINHUB_RONINOS_KEYRING).
QStringList roninosComponentFiles(const QString &aptListsDir);

// remote -> <installation>/appstream/<remote>/<arch>/active, for remotes that have AppStream data.
QMap<QString, QString> flatpakAppstreamDirs(const QString &installationPath, const QString &arch);

// (Re)create dir as an AppStream catalogue root holding links to the given files (xml/ or yaml/),
// and icons/<iconsOrigin> linking to iconsDir when both are given. Returns dir.
QString prepareCatalogDir(const QString &dir, const QStringList &files, const QString &iconsOrigin, const QString &iconsDir);

// Prepares <cacheRoot>/roninos and <cacheRoot>/flatpak-<remote> for every remote.
CatalogDirs prepareCatalog(const QString &cacheRoot, const QString &aptListsDir, const QString &roninosIconsDir,
                           const QString &flatpakInstallation, const QString &arch);
