#pragma once
#include <QByteArray>
#include <QList>
#include <QString>
#include <QStringList>

// Where a Flatpak app takes add-ons, from its own metadata or its runtime's ("[Extension ...]").
struct AddonPoint {
    QString name;               // an add-on's id, or what it starts with (subdirectories)
    QStringList versions;       // the branches that work here, best first
    bool subdirectories = false;
    bool automatic = false;     // Flatpak installs it with the app
    bool conditional = false;   // Flatpak decides by this PC's hardware
    bool runtime = false;       // the runtime's, so every app on it could take it
};

// One add-on that works with an app: the version for it, never another.
struct FlatpakAddon {
    QString id, ref, remote;    // ref: runtime/<id>/<arch>/<branch>
    bool installed = false;     // and in use by the app it was asked for
    bool present = false;       // on this PC, for this app or another
    bool wanted = false;        // this app is set to use it
    bool automatic = false;     // comes with the app: not removed on its own
};

// A runtime ref a remote offers or this PC has.
struct RuntimeRef {
    QString id, arch, branch, remote;
    bool installed = false;
};

QList<AddonPoint> addonPoints(const QByteArray &metadata, const QString &ownBranch, bool runtime);
// The app runs Windows or 32-bit programs (features=multiarch): Steam, Lutris, Bottles...
bool runsOtherPrograms(const QByteArray &metadata);
// Each add-on once, in the version its point asks for. gameLayers: with the runtime's (MangoHud, gamescope...).
QList<FlatpakAddon> matchAddons(const QList<AddonPoint> &points, const QList<RuntimeRef> &refs, const QString &arch, bool gameLayers);
