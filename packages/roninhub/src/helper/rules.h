#pragma once
#include <QHash>
#include <QSet>
#include <QString>
#include <QStringList>
#include <optional>

struct VendorApp;

// What RoninHub's root helper checks before it runs apt.

// Debian package names only: lowercase letters, digits, + . -, starting with a letter or digit.
bool validPackageName(const QString &name);
// A chosen update: a package name, or name:arch for a package of another architecture ("libc6:i386").
bool validUpgradeName(const QString &name);
// More names than any system has packages: a choice that long is refused before apt is asked.
constexpr int kMaxChosenUpdates = 20000;
// Why a chosen list of updates is refused, or empty: too many names, or one that isn't a package name.
QString chosenUpdatesProblem(const QStringList &names);

// Packages whose removal would break RoninOS.
QSet<QString> protectedPackages();   // data/protected-packages, built in
const char *protectedPackagesList();  // that file as it is (protected.cpp, made by CMake)
// The apps RoninOS preinstalls that RemoveDeb may take out: data/removable-apps, built in, without
// any protected package (the protected list always wins).
QSet<QString> removableApps();
const char *removableAppsList();      // that file as it is

struct RemovalVerdict {
    bool allowed = false;
    QString message;
};

// simulation: the output of `apt-get -s remove <name>`.
RemovalVerdict checkRemoval(const QString &simulation, const QSet<QString> &protectedNames, const QSet<QString> &importantPackages);

enum class AptMode { Install, Remove, DownloadOnly };

struct AptProgress {
    int percent;
    QString phase;
};

// One line from apt's APT::Status-Fd.
std::optional<AptProgress> parseAptStatus(const QString &line, AptMode mode);

// The RoninOS packages for a graphics driver RoninHub offers ("nvidia", "nvidia-legacy"), one apt
// run each, in order; empty for anything else.
// The apt runs (their arguments) that put a driver on the PC, in order; empty for an unknown driver.
// The apt runs that move this PC to a driver ("nvidia", "nvidia-legacy"); empty for any other name.
// prefsWithout580: apt's preference files without the 580 pin (preferencesWithout580Pin).
QList<QStringList> driverSteps(const QString &driver, const QString &prefsWithout580);
// The first of driverSteps(driver) that changes the driver the PC has (the purge); a run before it that
// fails has changed nothing of it. driverUndoEarly(driver): what takes out what the runs before it put
// in (580's pin), or nothing.
int driverFirstChangeStep(const QString &driver);
QStringList driverUndoEarly(const QString &driver);
// Copies apt's preference files (etcDir) to outDir, made fresh, leaving out the 580 pin.
bool preferencesWithout580Pin(const QString &etcDir, const QString &outDir);
// dkmsConfDir/no-autoinstall: DKMS's postinst builds no module (InstallDriver refuses then).
bool dkmsAutoinstallDisabled(const QString &dkmsConfDir = QStringLiteral("/etc/dkms"));
// modulesDir: /lib/modules, bootDir: /boot, dkmsConfDir: /etc/dkms. True when the NVIDIA driver's
// four modules are in every kernel DKMS builds a newly installed module for, each with headers:
// every kernel when autoinstall_all_kernels is set (Debian's default) or the running one isn't
// installed, otherwise the running kernel and the newest one; false when there is none. True with
// dkmsConfDir/no-autoinstall, where DKMS builds nothing.
bool nvidiaModulesBuilt(const QString &modulesDir, const QString &runningKernel = {}, const QString &bootDir = QStringLiteral("/boot"),
                        const QString &dkmsConfDir = QStringLiteral("/etc/dkms"));
// apt's output says dpkg stopped because the NVIDIA driver's DKMS package failed to configure (its
// module build failed), not because something couldn't be downloaded.
bool nvidiaBuildFailed(const QString &aptOutput);

// apt-get arguments for installing apps from the system's sources, with what they recommend or without,
// whatever apt's own setting says; never removes anything to make room.
QStringList aptInstallArgs(const QStringList &names, bool recommended);

// Job ids: unique across helper restarts (the helper exits when idle).
QString helperInstance();
QString jobId(const QString &instance, quint64 n);

// Changes when apt's lists or dpkg's status change; ListUpgrades answers from cache until then.
QString upgradesStamp(const QString &aptListsDir, const QString &statusFile);

// A downloaded .deb, after the helper copied it: its control fields against the architectures
// dpkg accepts and the packages RoninOS can't let a file replace.
struct FileVerdict {
    bool ok = false;
    QString error;    // D-Bus error name after org.roninos.Hub1.Error.
    QString message;
    QString package;
};
FileVerdict checkDebFile(const QHash<QString, QString> &fields, const QStringList &archs, const QSet<QString> &protectedNames,
                         const QSet<QString> &importantPackages);

// The file a caller names, as fstat saw it through the descriptor the helper opened.
struct CallerFile {
    bool regular;
    uint mode;
    uint owner;
    qint64 size;
};
// Empty when the helper may copy it; else the message for the caller.
QString checkCallerFile(const CallerFile &file, uint callerUid);

// greetd's config with (on) an [initial_session] that starts the RoninOS desktop for `user` at boot,
// or (off) without one; everything else kept. Null for a user name that is not a plain login name.
QString greetdWithAutologin(const QString &config, const QString &user, bool on);

// What to say when a downloaded file couldn't be copied into the helper's spool (errno).
QString copyFailureMessage(int error);

// True when apt stopped because it couldn't download: nothing was changed.
bool downloadFailed(const QString &aptOutput);

// A maker's own .deb (vendorapps.h) comes from its maker's signed apt source, read apart from the
// system's: `dir` holds everything of it. The configuration apt runs with (-c), and that one source.
QString vendorAptConfig(const QString &dir);
QString vendorSourceLine(const VendorApp &app);
// The source RoninHub leaves for an app whose .deb brings none: without it the app would never be updated.
QString vendorSourceFile(const VendorApp &app);
// apt's preferences for the maker's server: it gives its own packages, and never takes the place of one Debian or RoninOS has.
QString vendorPreferences(const VendorApp &app);
// The configuration that reads only the sources in `dir`/sources into the system's lists, for apt -c.
QString ownSourcesAptConfig(const QString &dir);
// What an `apt-get -s install` run would install, "name:arch=version" each, without `package`.
QStringList simulatedVersions(const QString &simulation, const QString &package);
// Why it couldn't be fetched, from apt's output.
// Whether apt refused a source for its signature, and not for want of a network or a captive portal's page.
bool signatureRefused(const QString &output);
// Whether apt failed for want of room. `full`: there is none where it writes. It then can't split a list from its
// signature, and calls it not signed.
bool noRoomLeft(const QString &output, bool full);
// The public keys in a file as makers publish them, in the form apt takes from a .gpg file; empty when it isn't one.
QByteArray publicKeys(const QByteArray &file);
// The same, as text: what apt takes from an .asc file.
QByteArray armouredKeys(const QByteArray &keys);
QString vendorFailure(const QString &output, const VendorApp &app, bool tempFull = false);
