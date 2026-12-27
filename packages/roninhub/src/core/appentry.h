#pragma once
#include <QList>
#include <QString>
#include <QStringList>

struct AppPackage {
    enum Kind { Flatpak, Deb };
    Kind kind = Flatpak;
    QString ref;     // Flatpak: app/<id>/<arch>/<branch>; deb: package name
    QString vendor;  // its maker, when this .deb is the maker's own and not RoninOS's (vendorapps.h)
    QString notice;  // what the person must know before installing it (vendorapps.h)
    QString remote;  // Flatpak remote (origin of the catalogue data); empty for deb
    QString version;
    qint64 downloadSize = 0;
    bool installed = false;
};

struct AppScreenshot {
    QString large;    // for the big view
    QString small;    // for its thumbnail
    QString caption;
};

// A Flatpak add-on's name and what it is. Its version is not here: AppStream keeps one of the many.
struct AddonText {
    QString name, summary;
};

struct AppEntry {
    QString id, name, summary, description, developer, license, iconPath;
    QString desktopId;  // the app's .desktop file name, from its launchable
    QStringList storeCategories;
    QStringList keywords;
    bool isAddon = false;
    bool verified = false;   // its maker confirmed the Flatpak is theirs
    QString makerSite;       // ...by this website; empty: some other way
    QString news;            // the newest version's changes: safe markup; empty: its maker says nothing
    QString newsVersion;
    qint64 newsDate = 0;     // seconds since the epoch; 0: unknown
    QList<AppPackage> packages;
    QList<AppScreenshot> screenshots;

    const AppPackage *package(AppPackage::Kind kind) const;
    const AppPackage *preferred() const;
};
