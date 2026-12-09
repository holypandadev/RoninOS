#pragma once
#include <QList>
#include <QObject>

#include "appentry.h"
#include "job.h"

struct IFlatpak;

// The architecture Flatpak installs for (x86_64 on RoninOS).
QString flatpakArch();

struct InstalledFlatpak {
    QString id;       // app id
    QString ref;      // app/<id>/<arch>/<branch>
    QString remote;
    QString version;  // from the app's AppStream data
};

// Flatpak apps through libflatpak: the system installation, or a user installation at
// $RONINHUB_FLATPAK_INSTALLATION (tests). Long actions run on a worker thread.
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
    Job *refreshAppstream();

private:
    struct Private;
    Private *d;
};
