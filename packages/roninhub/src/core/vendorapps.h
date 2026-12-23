#pragma once
#include <QList>
#include <QString>
#include <QStringList>

// An app whose own maker has a .deb RoninHub offers (Steam from Valve): where it is, and the key
// that signs it. The list is the package's own file, written only by root: nobody else adds to it.
struct VendorApp {
    QString app;       // its id in Flathub's catalogue, which has its name, picture and texts
    QString name, vendor;
    QString package;
    QString url, suite, component;
    QString keyring;   // full path
};
QList<VendorApp> vendorApps();

// The apt source files `package` ships as its own configuration (dpkg's conffiles). `remove` leaves
// them behind while the key that signs them goes with the package, and from then on every check for
// updates complains (Valve's steam-stable.list): such a package is purged.
QStringList shippedSources(const QString &package);
