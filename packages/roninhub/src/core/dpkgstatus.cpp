#include "dpkgstatus.h"

#include <QFile>
#include <functional>

namespace {

using Stanza = QHash<QString, QString>;

// Calls `each` with the fields of every stanza in dpkg's status file (continuation lines skipped, but in relationships).
void readStanzas(const QString &statusFile, const std::function<void(const Stanza &)> &each)
{
    QFile f(statusFile);
    if (!f.open(QIODevice::ReadOnly))
        return;
    Stanza s;
    QString last;
    while (!f.atEnd()) {
        QString line = QString::fromUtf8(f.readLine());
        while (line.endsWith(QLatin1Char('\n')) || line.endsWith(QLatin1Char('\r')))
            line.chop(1);
        if (line.isEmpty()) {
            if (!s.isEmpty())
                each(s);
            s.clear();
            continue;
        }
        if (line.front().isSpace()) {
            // a relationship split over lines; the long ones (Conffiles, Description) are not needed
            if (last == QLatin1String("Provides") || last == QLatin1String("Depends") || last == QLatin1String("Pre-Depends"))
                s[last] += QLatin1Char(' ') + line.trimmed();
            continue;
        }
        const qsizetype colon = line.indexOf(QLatin1Char(':'));
        last = line.left(qMax(qsizetype(0), colon));
        if (colon > 0)
            s.insert(last, line.mid(colon + 1).trimmed());
    }
    if (!s.isEmpty())
        each(s);
}

// the first word is what is wanted of it: "hold ok installed", kept at its version (apt-mark hold), is installed too
bool isInstalled(const Stanza &s) { return s.value(QStringLiteral("Status")).endsWith(QLatin1String(" ok installed")); }

// "vkbasalt" the PC's own, "vkbasalt:i386" another, as apt says them
QString nameByArch(const Stanza &s)
{
    const QString package = s.value(QStringLiteral("Package")), arch = s.value(QStringLiteral("Architecture"));
    return arch.isEmpty() || arch == QLatin1String("amd64") || arch == QLatin1String("all") ? package : package + QLatin1Char(':') + arch;
}


// One name per line, # comments.
QSet<QString> readPackageList(const QString &file)
{
    QSet<QString> out;
    QFile f(file);
    if (!f.open(QIODevice::ReadOnly))
        return out;
    for (const QByteArray &line : f.read(1 << 20).split('\n')) {
        const QString name = QString::fromUtf8(line).trimmed();
        if (!name.isEmpty() && !name.startsWith(QLatin1Char('#')))
            out.insert(name);
    }
    return out;
}

} // namespace

QSet<QString> protectedPackageList()
{
    return readPackageList(qEnvironmentVariable("RONINHUB_PROTECTED_PACKAGES", QStringLiteral("/usr/share/roninhub/protected-packages")));
}

QSet<QString> preinstalledPackageList()
{
    return readPackageList(qEnvironmentVariable("RONINHUB_REMOVABLE_APPS", QStringLiteral("/usr/share/roninhub/removable-apps")));
}

QHash<QString, QString> installedDebs(const QString &statusFile)
{
    QHash<QString, QString> out;
    readStanzas(statusFile, [&](const Stanza &s) {
        if (isInstalled(s) && !s.value(QStringLiteral("Package")).isEmpty())
            out.insert(s.value(QStringLiteral("Package")), s.value(QStringLiteral("Version")));
    });
    return out;
}

QSet<QString> installedByArch(const QString &statusFile)
{
    QSet<QString> out;
    readStanzas(statusFile, [&](const Stanza &s) {
        if (isInstalled(s) && !s.value(QStringLiteral("Package")).isEmpty())
            out.insert(nameByArch(s));
    });
    return out;
}

QSet<QString> heldByArch(const QString &statusFile)
{
    QSet<QString> out;
    readStanzas(statusFile, [&](const Stanza &s) {
        if (isInstalled(s) && s.value(QStringLiteral("Status")).startsWith(QLatin1String("hold ")) && !s.value(QStringLiteral("Package")).isEmpty())
            out.insert(nameByArch(s));
    });
    return out;
}

QSet<QString> presentDebs(const QString &statusFile)
{
    QSet<QString> out;
    readStanzas(statusFile, [&](const Stanza &s) {
        const QStringList status = s.value(QStringLiteral("Status")).split(QLatin1Char(' '));
        // only configuration files left (rc) is not there: a package that comes back from rc during a
        // change belongs to the change
        if (status.size() == 3 && status.at(2) != QLatin1String("not-installed") && status.at(2) != QLatin1String("config-files")
            && !s.value(QStringLiteral("Package")).isEmpty())
            out.insert(s.value(QStringLiteral("Package")));
    });
    return out;
}

QSet<QString> roninosPackages(const QString &statusFile)
{
    QSet<QString> out;
    readStanzas(statusFile, [&](const Stanza &s) {
        if (isInstalled(s) && s.value(QStringLiteral("Maintainer")).startsWith(QLatin1String("holypanda.dev ")))
            out.insert(s.value(QStringLiteral("Package")));
    });
    return out;
}

QHash<QString, QString> installedFields(const QString &statusFile, const QString &package)
{
    QHash<QString, QString> out;
    readStanzas(statusFile, [&](const Stanza &s) {
        if (out.isEmpty() && isInstalled(s) && s.value(QStringLiteral("Package")) == package)
            out = s;
    });
    return out;
}

QSet<QString> importantInstalledPackages(const QString &statusFile)
{
    QSet<QString> out;
    readStanzas(statusFile, [&](const Stanza &s) {
        const QString priority = s.value(QStringLiteral("Priority"));
        if (isInstalled(s) && (s.value(QStringLiteral("Essential")) == QLatin1String("yes") || priority == QLatin1String("required")
                               || priority == QLatin1String("important")))
            out.insert(s.value(QStringLiteral("Package")));
    });
    return out;
}
