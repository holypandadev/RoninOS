#pragma once
#include <QMap>
#include <QStringList>

// a newer than b, as dpkg orders versions
bool newerVersion(const QString &a, const QString &b);

struct CatalogDirs {
    QStringList flatpak;  // one prepared catalogue directory per Flatpak remote
    QStringList roninos;  // the RoninOS repo's catalogue
};

// *Components-<arch>.yml(.gz) files in the apt lists directory that belong to a source whose
// Release file says "Origin: RoninOS" and is signed with RoninOS's key (RONINHUB_RONINOS_KEYRING).
QStringList roninosComponentFiles(const QString &aptListsDir);

// The text of one of apt's Packages lists, compressed (Acquire::GzipIndexes) or not; null if it can't be read,
// never for a list with nothing in it.
QByteArray aptListText(const QString &path);

// What InstallDeb installs for a RoninOS app (review of lab/roninhub-audit8): the newest version
// RoninOS's signed lists have (empty when they have none), and the host of another source that has
// that same version too, if any (apt could take it from either).
struct StoreCandidate {
    QString version;
    QString otherSource;
};
StoreCandidate roninosCandidate(const QString &aptListsDir, const QString &package);

// Fills `into` with links to the apt lists of the sources Debian or RoninOS signed, and no other: apt
// told to read its lists there knows of nothing a source added by a .deb has, under any name or version.
// False when there are none.
bool linkTrustedLists(const QString &aptListsDir, const QString &into);

// remote -> <installation>/appstream/<remote>/<arch>/active, for remotes that have AppStream data.
QMap<QString, QString> flatpakAppstreamDirs(const QString &installationPath, const QString &arch);

// (Re)create dir as an AppStream catalogue root holding links to the given files (xml/ or yaml/),
// and icons/<iconsOrigin> linking to iconsDir when both are given. Returns dir.
QString prepareCatalogDir(const QString &dir, const QStringList &files, const QString &iconsOrigin, const QString &iconsDir);

// Prepares <cacheRoot>/roninos and <cacheRoot>/flatpak-<remote> for every remote.
CatalogDirs prepareCatalog(const QString &cacheRoot, const QString &aptListsDir, const QString &roninosIconsDir,
                           const QString &flatpakInstallation, const QString &arch);
