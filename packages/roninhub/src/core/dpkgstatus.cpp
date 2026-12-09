#include "dpkgstatus.h"

#include <QFile>

QHash<QString, QString> installedDebs(const QString &statusFile)
{
    QHash<QString, QString> out;
    QFile f(statusFile);
    if (!f.open(QIODevice::ReadOnly | QIODevice::Text))
        return out;
    QString package, version;
    bool installed = false;
    auto flush = [&] {
        if (installed && !package.isEmpty())
            out.insert(package, version);
        package.clear();
        version.clear();
        installed = false;
    };
    while (!f.atEnd()) {
        const QString line = QString::fromUtf8(f.readLine()).chopped(1);
        if (line.isEmpty()) {
            flush();
            continue;
        }
        if (line.startsWith(QLatin1String("Package: ")))
            package = line.mid(9).trimmed();
        else if (line.startsWith(QLatin1String("Version: ")))
            version = line.mid(9).trimmed();
        else if (line.startsWith(QLatin1String("Status: ")))
            installed = line.mid(8).trimmed() == QLatin1String("install ok installed");
    }
    flush();
    return out;
}
