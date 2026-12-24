#include "pluginneeds.h"

#include "extrapackages.h"

#include <QRegularExpression>

QHash<QString, QString> pluginNeedPackages()
{
    QHash<QString, QString> out;
    for (const ExtraPackage &p : extraPackages())
        for (const QString &name : p.names)
            out.insert(name, p.package);
    return out;
}

namespace {
const QRegularExpression note(QStringLiteral("\\s*\\(([^)]*)\\)?")), version(QStringLiteral("\\s*[<>=].*$")),
    either(QStringLiteral("\\s+or\\s+|\\s*/\\s*"));
QStringList namesIn(QString need) { return need.remove(note).remove(version).trimmed().split(either, Qt::SkipEmptyParts); }
QString packageOf(const QString &name, const QHash<QString, QString> &packages) { return packages.value(name, packages.value(name.toLower())); }
}

QSet<QString> pluginUses(const QStringList &needs, const QHash<QString, QString> &packages)
{
    QSet<QString> out;
    for (const QString &need : needs)
        for (const QString &one : namesIn(need))
            if (const QString p = packageOf(one, packages); !p.isEmpty())
                out.insert(p);
    return out;
}

PluginNeeds pluginNeeds(const QStringList &needs, const QHash<QString, QString> &packages, const QSet<QString> &installed,
                        const std::function<bool(const QString &)> &hasProgram)
{
    static const QRegularExpression program(QStringLiteral("\\A[A-Za-z0-9][A-Za-z0-9+._-]*\\z"));
    PluginNeeds out;
    for (const QString &need : needs) {
        const QString said = note.match(need).captured(1).toLower();
        // not needed to work, or another system's name for it
        if (said.contains(QLatin1String("optional")) || said.contains(QLatin1String(" only")) || said == QLatin1String("fedora") || said == QLatin1String("arch"))
            continue;
        QString package;
        bool here = false;
        for (const QString &one : namesIn(need)) {
            const QString p = packageOf(one, packages);
            here = here || (!p.isEmpty() && installed.contains(p)) || (program.match(one).hasMatch() && hasProgram(one));
            if (package.isEmpty())
                package = p;
        }
        if (here)
            continue;
        if (package.isEmpty())
            out.possible = false;
        else if (!out.packages.contains(package))
            out.packages << package;
    }
    return out;
}
