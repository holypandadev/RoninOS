#pragma once
#include <QList>
#include <QString>

// The disks apps were installed on besides the main one. Each is one more system-wide Flatpak
// installation, described by the helper in /etc/flatpak/installations.d/roninhub-<uuid>.conf.
struct AppsDisk {
    QString id;    // the Flatpak installation's: roninhub-<uuid>
    QString uuid;
    QString name;  // the disk's, for the person
    QString path;  // <mount point>/RoninOS-apps/flatpak
    QString mountPoint() const;
    // Connected and mounted: its folder may exist without the disk, empty, on the main one.
    bool ready() const;
};

extern const QString kAppsFolder;  // "/RoninOS-apps/flatpak"

QString installationsDir();                 // $RONINHUB_INSTALLATIONS_D in tests
QString appsDiskFile(const QString &uuid);  // its .conf
QString appsDiskId(const QString &uuid);
QString appsDiskConf(const AppsDisk &disk);
QList<AppsDisk> appsDisks();
// The UUID of the disk new apps go to; empty: the main disk. (/var/lib/roninhub/apps-disk)
QString appsDiskChoiceFile();
QString chosenAppsDisk();
// Apps (their ids) in an installation, from its folders.
// Puts the launchers, icons and D-Bus services (some launchers start their app through one) of the apps on ready disks in the user's own data folder (dataHome,
// ~/.local/share), as links: the app menu watches that folder already, so an app shows as soon as it
// is installed. A link to a disk that isn't there is broken, and the app leaves the menu until the
// disk is back. Links to apps no longer installed go. Files that aren't such links are never touched.
void shareDiskLaunchers(const QString &dataHome);
QStringList appsIn(const QString &installationPath);
