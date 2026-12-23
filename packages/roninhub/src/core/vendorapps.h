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

bool isVendorPackage(const QString &package);

// The apt source files that go when `package` is removed. dpkg's `remove` leaves the ones shipped as
// configuration, while the key that signs them goes with the package's files, and from then on every
// check for updates complains (Valve's steam-stable.list). A maker's package of the list above is
// purged; for any other only the source goes, as a purge may delete data it keeps in /var/lib.
QStringList sourcesGoneWith(const QString &package);
