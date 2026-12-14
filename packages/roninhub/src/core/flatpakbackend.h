#pragma once
#include <QList>
#include <QObject>

#include "appentry.h"
#include "job.h"
#include "localfile.h"

struct IFlatpak;

// The architecture Flatpak installs for (x86_64 on RoninOS).
QString flatpakArch();
// The message the user sees when installing <name> fails with Flatpak's error text <error>.
QString flatpakFailureMessage(const QString &error, const QString &name);

struct InstalledFlatpak {
    QString id;       // app id
    QString ref;      // app/<id>/<arch>/<branch>
    QString remote;
    QString version;  // from the app's AppStream data
    bool user = false;  // in the user's own installation (apps installed from downloaded files)
    bool updatable = true;  // false: its remote has no URL (a bundle that didn't say where it comes from)
};

// Reading a downloaded .flatpak bundle (offline) or .flatpakref (asks its server for the app's
// permissions). knownRemoteUrls: the remotes already set up, so a new source can be pointed out.
FileInfo inspectFlatpakBundle(const QString &path, const QStringList &knownRemoteUrls);
FileInfo inspectFlatpakRef(const QString &path, const QStringList &knownRemoteUrls);

// Flatpak apps through libflatpak: the system installation (or one at $RONINHUB_FLATPAK_INSTALLATION
// in tests), plus the user's own installation ($RONINHUB_FLATPAK_USER_INSTALLATION in tests), where
// downloaded Flatpak files go. Long actions run on a worker thread.
class FlatpakBackend : public QObject
{
    Q_OBJECT
public:
    explicit FlatpakBackend(QObject *parent = nullptr);
    ~FlatpakBackend() override;

    QString installationPath() const;
    QList<InstalledFlatpak> installedApps() const;
    QList<InstalledFlatpak> updates() const;  // installed apps with a newer commit on their remote

    // name is used in messages ("Couldn't download Krita. ...").
    Job *install(const QString &ref, const QString &remote, const QString &name);
    Job *remove(const QString &ref, const QString &name);
    Job *updateAll();
    Job *update(const QString &ref, bool user);  // one app; flatpak updates its runtime with it when needed
    Job *removeUnused();
    Job *refreshAppstream();
    Job *installBundle(const QString &path, const QString &name);
    Job *installRef(const QString &path, const QString &name);
    QStringList remoteUrls() const;  // of both installations

private:
    struct Private;
    Private *d;
};
