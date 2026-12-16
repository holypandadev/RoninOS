#include "dpkgstatus.h"

#include <QFile>
#include <functional>

namespace {

using Stanza = QHash<QString, QString>;

// Calls `each` with the fields of every stanza in dpkg's status file (continuation lines skipped).
void readStanzas(const QString &statusFile, const std::function<void(const Stanza &)> &each)
{
    QFile f(statusFile);
    if (!f.open(QIODevice::ReadOnly))
        return;
    Stanza s;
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
        if (line.front().isSpace())
            continue;
        const qsizetype colon = line.indexOf(QLatin1Char(':'));
        if (colon > 0)
            s.insert(line.left(colon), line.mid(colon + 1).trimmed());
    }
    if (!s.isEmpty())
        each(s);
}

bool isInstalled(const Stanza &s) { return s.value(QStringLiteral("Status")) == QLatin1String("install ok installed"); }

} // namespace

QHash<QString, QString> installedDebs(const QString &statusFile)
{
    QHash<QString, QString> out;
    readStanzas(statusFile, [&](const Stanza &s) {
        if (isInstalled(s) && !s.value(QStringLiteral("Package")).isEmpty())
            out.insert(s.value(QStringLiteral("Package")), s.value(QStringLiteral("Version")));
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
