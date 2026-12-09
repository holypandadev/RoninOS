#pragma once
#include <QList>
#include <QString>
#include <QStringList>

struct AppPackage {
    enum Kind { Flatpak, Deb };
    Kind kind = Flatpak;
    QString ref;     // Flatpak: app/<id>/<arch>/<branch>; deb: package name
    QString remote;  // Flatpak remote (origin of the catalogue data); empty for deb
    QString version;
    qint64 downloadSize = 0;
    bool installed = false;
};

struct AppEntry {
    QString id, name, summary, description, developer, license, iconPath;
    QString desktopId;  // the app's .desktop file name, from its launchable
    QStringList storeCategories;
    QStringList keywords;
    bool isAddon = false;
    QList<AppPackage> packages;

    const AppPackage *package(AppPackage::Kind kind) const;
    const AppPackage *preferred() const;
};
