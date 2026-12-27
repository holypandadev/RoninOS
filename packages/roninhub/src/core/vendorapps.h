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
    QString url, suite, component;   // no component where the suite is a folder ("/": DBeaver, Sublime Text)
    QString keyring;   // full path
    QString keyUrl = {};       // where its maker publishes the key, for when the one in `keyring` is no longer the one
    // What its page says, for an app Flathub doesn't have; no summary: Flathub's page is the one.
    struct Page {
        QString summary, description, license, desktopId, icon;
        QStringList categories, keywords;
    } page = {};
    QString notice = {};       // what the person must know first; with one, this .deb isn't the one RoninHub recommends
    QStringList needs = {};    // packages it depends on that only its maker's source has (brave-keyring)
};
QList<VendorApp> vendorApps();

bool isVendorPackage(const QString &package);

// The apt source files that go when `package` is removed. dpkg's `remove` leaves the ones shipped as
// configuration, while the key that signs them goes with the package's files, and from then on every
// check for updates complains (Valve's steam-stable.list). A maker's package of the list above is
// purged, and every source of its maker's address goes, whoever wrote it: its own scripts (1Password)
// or RoninHub; not the ones the person had before it
// (sourcesFromBefore), nor any that another app needs. For any other package only the source goes, as a purge may delete data it keeps in /var/lib.
QStringList sourcesGoneWith(const QString &package, bool needsStay = false);

// Whether another installed package comes from the same address (1password-cli, code-insiders): its source stays.
// What the app needs from there and apt brought for it goes with it, unless needsStay; what the person installed stays.
bool makersSourceIsShared(const QString &package, bool needsStay = false);

// The record of the maker's sources that were there before RoninHub installed `package`: the person's own.
QString sourcesFromBefore(const QString &package);

// The keys that go with those sources: no package owns them, and no source that stays names them.
QStringList keysGoneWith(const QString &package, const QStringList &sources);
