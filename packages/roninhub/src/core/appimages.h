#pragma once
#include <QList>
#include <QString>

#include <functional>

#include "backends.h"
#include "localfile.h"

// AppImages added to the user's apps: the file in ~/Applications, a launcher in
// ~/.local/share/applications/roninhub-appimage-<id>.desktop and its icon in
// ~/.local/share/roninhub/appimages. Nothing here ever runs an AppImage: the launcher and icon
// come out of its squashfs through unsquashfs, into a private temporary directory.
namespace AppImages {

FileInfo inspect(const QString &path);
// Returns the new app's id; on failure an empty id and *error set to a plain message.
QString add(const QString &path, QString *error);
QList<InstalledAppImage> list();
bool remove(const QString &id, QString *error);

// Updates, for AppImages that carry update information (zsync or GitHub releases + zsync).
// Asks the network; returns whether a different file is published. *error set when it couldn't ask.
bool hasUpdate(const InstalledAppImage &app, QString *error = nullptr);
// Stops update checks under way (their downloads are aborted) until cancelChecks(false).
void cancelChecks(bool cancel);
bool checksCancelled();
// Downloads what changed (zsync), checks it against the published SHA-1, and only then puts it in
// place of the old file with one rename. progress: 0-100.
bool update(const QString &id, QString *error, const std::function<void(int)> &progress = {});

QString applicationsDir();  // ~/Applications
QString launcherFile(const QString &id);

} // namespace AppImages
