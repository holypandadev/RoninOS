#pragma once
#include <QUrl>
#include <QByteArray>
#include <QHash>
#include <QSet>
#include <QString>
#include <QStringList>

// Reading downloaded files (.deb, Flatpak bundles and refs, AppImages) without running them.

enum class FileKind { Unknown, Deb, FlatpakBundle, FlatpakRef, AppImage, OldAppImage };

// By content; a Flatpak bundle (a GVariant file) is recognised by its ".flatpak" name.
FileKind detectKind(const QString &path);

// What the file page shows; error is set when the file can't be installed.
struct FileInfo {
    QString path;
    FileKind kind = FileKind::Unknown;
    QString id;         // package name, Flatpak app id or AppImage slug
    QString name, version, summary, publisher, iconPath;
    qint64 size = 0;    // the file's size in bytes
    QStringList pullsIn;      // other packages a .deb installs with it
    QStringList replaces;     // installed packages a .deb takes the place of
    QStringList permissions;  // a Flatpak app's permissions, in plain words
    bool addsSource = false;  // a new apt source or Flatpak remote
    QString error;
};

// "Field: value" stanzas as dpkg-deb --field prints them (continuation lines joined with \n).
QHash<QString, QString> parseControl(const QString &text);

// dataPaths: the package's files ("./etc/apt/sources.list.d/x.list"); scripts: maintainer scripts by name.
bool addsAptSource(const QStringList &dataPaths, const QHash<QString, QByteArray> &scripts);

// From `apt-get -s install <file>`: the other packages it would install ("Inst name (...)").
QStringList simulatedInstalls(const QString &simulation, const QString &self);
// From a failed simulation: the dependencies apt can't satisfy, e.g. "libfoo1 (>= 2)".
QStringList missingFromSimulation(const QString &simulation);
// The packages a simulation removes ("Remv name [version]", or "Purg" for a purge), without the architecture.
QStringList simulatedRemovals(const QString &simulation);
// The names in a field like Depends or Provides ("a (>= 1) | b, c"): a, b, c.
QStringList relationNames(const QString &field);
// Of the packages installing a .deb removes, the ones it leaves the PC without: all but those it takes
// the place of (its control fields name them in both Provides and Replaces). Kernels, RoninOS's own
// and `keep` never can be replaced by a file.
QStringList lostWith(const QStringList &removed, const QHash<QString, QString> &fields, const QSet<QString> &keep);
// "a", "a and b", "a, b and c".
QString nameList(const QStringList &names);
// From a simulation: the installed version of `self` when apt would replace it with an older one.
QString downgradedFrom(const QString &simulation, const QString &self);

// A Flatpak app's metadata keyfile, as sentences a person understands.
QStringList plainPermissions(const QByteArray &metadata);

// Where an ELF file's own bytes end (the end of its section header table); 0 if not ELF.
// An AppImage's squashfs starts there.
qint64 elfEnd(const QByteArray &header);

// A safe file-name stem for ~/Applications and the launcher: letters, digits, . _ -.
QString appImageSlug(const QString &fileName);

// One argument quoted for a desktop file's Exec= (desktop entry spec rules).
QString quoteExecArg(const QString &arg);

// The launcher RoninHub installs for an AppImage, from the .desktop file inside it.
QString makeLauncher(const QString &embeddedDesktop, const QString &appImagePath, const QString &iconPath);

// An AppImage's update information: the text in its .upd_info ELF section ("" if none).
// elf: the file's bytes up to elfEnd().
QString appImageUpdateInfo(const QByteArray &elf);

struct UpdateSource {
    enum Kind { None, Zsync, GitHubZsync, Unsupported } kind = None;
    QString url;                     // Zsync: the .zsync file
    QString owner, repo, tag, glob;  // GitHubZsync: where the release asset is
};
UpdateSource parseUpdateInfo(const QString &info);
// Where updates may come from: https, or plain http from this machine only.
bool updateUrlAllowed(const QUrl &url);

// The header of a .zsync control file.
struct ZsyncHeader {
    QString filename, url, sha1;
    qint64 length = 0;
    bool valid() const { return sha1.size() == 40 && length > 0; }
};
ZsyncHeader parseZsyncHeader(const QByteArray &data);

// From a GitHub release (API JSON): the download URL of the asset whose name matches glob.
QString releaseAssetUrl(const QByteArray &releaseJson, const QString &glob);

// The member of a .deb's file list to show as its icon ("./usr/share/icons/...png"), from the Icon=
// its launcher names (a theme name or a path) and the package name; empty when it has none.
QString debIconMember(const QStringList &paths, const QString &iconName, const QString &package);

// "png" or "svg" when data is an icon RoninHub keeps: at most 512 KiB, a PNG from 1 to 1024 px a side,
// or an SVG with no scripts, foreign content or outside references. Empty: not kept.
QString sanitizedIconSuffix(const QByteArray &data);
// Whether the Icon= address of a .flatpakref may be fetched: https only.
bool refIconUrlAllowed(const QString &url);
// Keeps an icon read from a downloaded file in RoninHub's cache as <id>.png or <id>.svg, if
// sanitizedIconSuffix accepts it; returns its path, or empty.
QString keepIcon(const QByteArray &data, const QString &id);
