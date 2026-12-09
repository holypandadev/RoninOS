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

// Files present after an install that were not there before.
QStringList newFiles(const QStringList &before, const QStringList &after);

struct SkippedSource {
    QString file;
    QString url;
    QString reason;  // "couldn't be reached", "its signature isn't valid", ...
};
// The sources an `apt-get update` run failed on, from its output.
QList<SkippedSource> failedSources(const QString &aptUpdateOutput, const QList<AptSource> &sources);

// "Skipped updates from <name> (<host>): <reason>." for Updates.
QString skippedSentence(const QString &name, const SkippedSource &s);
