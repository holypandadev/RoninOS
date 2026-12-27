#pragma once
#include <QList>
#include <QString>
#include <QStringList>

// apt sources added by software from outside RoninOS (Steam, Chrome, VS Code...), and the ones
// apt-get update could not use.

struct AptSource {
    QString file;     // path of the .list / .sources file
    QString url;      // its first URI
    QString keyring;  // signed-by keyring file, if it names one
};

// The sources in one file; .list ("deb [signed-by=...] URL suite comp") or deb822 .sources.
// Commented-out and disabled entries don't count: they update nothing.
QList<AptSource> parseSourceFile(const QString &path, const QString &text);

// "google-chrome" for /etc/apt/sources.list.d/google-chrome.sources.
QString sourceStem(const QString &file);

// False for RoninOS's and Debian's own source files.
bool isExternalSourceFile(const QString &fileName);

// How the names of the lists apt downloads from a source's URL start: "deb.debian.org_debian_" for
// http://deb.debian.org/debian. Empty for something that is no URL.
QString aptListPrefix(const QString &url);

// Whether both are the same address for apt, for which two sources with different keys make it refuse every source.
bool sameSourceUrl(const QString &a, const QString &b);

// Files present after an install that were not there before.
QStringList newFiles(const QStringList &before, const QStringList &after);

inline const QString kBadSignature = QStringLiteral("its signature isn't valid");
struct SkippedSource {
    QString file;
    QString url;
    QString reason;  // "couldn't be reached", "its signature isn't valid", ...
};
// The sources an `apt-get update` run failed on, from its output.
QList<SkippedSource> failedSources(const QString &aptUpdateOutput, const QList<AptSource> &sources);

// True when an `apt-get update` run failed only for want of a network: at least one index couldn't
// be fetched, and every one of them failed on name resolution, a connection, or a captive portal's
// reply. A signature, a hash or any other reason makes it a real failure.
bool refreshFailedForNetwork(const QString &aptUpdateOutput);
// No room to write in one of these folders (one that isn't there says nothing).
bool folderFull(const QStringList &dirs);
inline const QString kNoRoom = QStringLiteral("There isn't enough free space. Free up some space and try again.");
// The helper's message for a refresh that failed that way; RoninHub tells it apart from a real one.
inline const QString kRefreshNoRoom = QStringLiteral("There isn't enough free space to check for updates. Free up some space and try again.");
inline const QString kRefreshNoNetwork = QStringLiteral("Couldn't reach the update servers. Check your internet connection.");

// True when apt couldn't download a package because its server no longer has it (a 404): the system's
// list names a version a newer batch replaced (21 Dec). Not a network problem.
bool downloadGoneFromServer(const QString &aptOutput);
// What RoninHub says then, after what it couldn't do: never to check the internet connection.
inline const QString kPackagesChanged = QStringLiteral("The packages on the update servers changed since they were last checked. "
                                                       "Check for updates, then try again.");

// "Skipped updates from <name> (<host>): <reason>." for Updates.
QString skippedSentence(const QString &name, const SkippedSource &s);
