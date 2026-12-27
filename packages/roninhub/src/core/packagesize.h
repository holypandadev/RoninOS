#pragma once
#include <QByteArray>
#include <QHash>
#include <QString>
#include <atomic>

struct VendorApp;

// What a .deb takes, in bytes; 0: not known.
struct PackageSize {
    qint64 download = 0;
    qint64 disk = 0;
};

// The newest version of `package` for this kind of PC in a Packages list's text.
PackageSize newestInList(const QByteArray &list, const QString &package);

// Where a maker's source has its Packages list.
QString makersListUrl(const VendorApp &app);

// Asks the maker's server: its source isn't on this PC before the app is installed. Blocks, up to
// 10 seconds or until `stop` is set, so never on the UI thread.
PackageSize sizeFromMaker(const VendorApp &app, const std::atomic<bool> &stop);

// The packages `apt-get --print-uris install` would download, with what each takes: "krita" or, for another architecture, "krita:i386".
QHash<QString, qint64> downloadsIn(const QByteArray &uris);
// What those packages take on the disk, from `apt-cache show`.
qint64 diskIn(const QByteArray &shown);
