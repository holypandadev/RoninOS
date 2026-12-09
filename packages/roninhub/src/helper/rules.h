#pragma once
#include <QSet>
#include <QString>
#include <QStringList>
#include <optional>

// What RoninHub's root helper checks before it runs apt.

// Debian package names only: lowercase letters, digits, + . -, starting with a letter or digit.
bool validPackageName(const QString &name);

// Packages whose removal would break RoninOS.
QSet<QString> protectedPackages();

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

// apt-get arguments for installing a RoninOS app; never removes anything to make room.
QStringList aptInstallArgs(const QString &name);

// Job ids: unique across helper restarts (the helper exits when idle).
QString helperInstance();
QString jobId(const QString &instance, quint64 n);

// Changes when apt's lists or dpkg's status change; ListUpgrades answers from cache until then.
QString upgradesStamp(const QString &aptListsDir, const QString &statusFile);
