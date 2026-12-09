#pragma once
#include <QSet>
#include <QString>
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
