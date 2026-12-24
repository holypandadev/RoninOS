#pragma once
#include <QHash>
#include <QList>
#include <QString>
#include <QStringList>
#include <optional>

// Debian packages RoninHub installs that are no app: the programs a plugin of the desktop needs, and what
// goes with a .deb app (gamescope and vkBasalt with Steam). A closed list, in the package's own file.
struct ExtraPackage {
    QString package;      // exactly as apt names it, never with an architecture or a version
    QStringList also;     // the same one for 32-bit games: goes in and out with it
    QStringList names;    // what plugins call it, when one needs it
    QString app, name, summary, launch, note;   // that app's id in the catalogue, and what its page says
    QString why;
};
inline constexpr char kExtraPackagesFile[] = "/usr/share/roninhub/extra-packages.json";

// All of it or nothing: one entry that isn't right, and there is no list. For the helper (`mineOnly`) neither
// when it is a link, or a file someone else owns or can write.
std::optional<QList<ExtraPackage>> readExtraPackages(const QString &file, bool mineOnly, QString *problem = nullptr);
// More than one person has an account here: what came with one's plugin may be in use by another.
bool sharedPc(const QString &passwdFile = QStringLiteral("/etc/passwd"));
// It has an entry in the apps menu: someone may use it as an app, whatever brought it.
bool inAppsMenu(const QString &package, const QString &dpkgInfoDir = QStringLiteral("/var/lib/dpkg/info"));
// The window's (RONINHUB_EXTRA_PACKAGES or that file). The helper reads that file, whatever the environment says.
QList<ExtraPackage> extraPackages();
