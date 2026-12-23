#include "desktopentries.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QSet>

namespace {
struct Raw {
    DesktopEntry entry;
    bool visible = false;
};

Raw readRaw(const QString &path)
{
    Raw r;
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly))
        return r;
    r.entry.id = QFileInfo(path).completeBaseName();
    bool inMain = false, application = false, hidden = false;
    const QStringList lines = QString::fromUtf8(f.readAll()).split(QLatin1Char('\n'));
    for (QString line : lines) {
        line = line.trimmed();
        if (line.startsWith(QLatin1Char('['))) {
            inMain = line == QLatin1String("[Desktop Entry]");
            continue;
        }
        if (!inMain || line.startsWith(QLatin1Char('#')))
            continue;
        const qsizetype eq = line.indexOf(QLatin1Char('='));
        if (eq < 0)
            continue;
        const QString key = line.left(eq).trimmed(), value = line.mid(eq + 1).trimmed();
        if (key == QLatin1String("Name"))
            r.entry.name = value;
        else if (key == QLatin1String("Icon"))
            r.entry.icon = value;
        else if (key == QLatin1String("Exec"))
            r.entry.exec = value;
        else if (key == QLatin1String("MimeType"))
            r.entry.mimeTypes = value.split(QLatin1Char(';'), Qt::SkipEmptyParts);
        else if (key == QLatin1String("Categories"))
            r.entry.categories = value.split(QLatin1Char(';'), Qt::SkipEmptyParts);
        else if (key == QLatin1String("Type"))
            application = value == QLatin1String("Application");
        else if ((key == QLatin1String("NoDisplay") || key == QLatin1String("Hidden")) && value == QLatin1String("true"))
            hidden = true;
    }
    r.visible = application && !hidden && !r.entry.name.isEmpty() && !r.entry.exec.isEmpty();
    return r;
}
}  // namespace

DesktopEntry readDesktopEntry(const QString &path) { return readRaw(path).entry; }

QList<DesktopEntry> installedApps(const QStringList &dataDirs)
{
    QList<DesktopEntry> out;
    QSet<QString> seen;
    for (const QString &dir : dataDirs) {
        const QDir apps(dir + QStringLiteral("/applications"));
        for (const QFileInfo &fi : apps.entryInfoList({QStringLiteral("*.desktop")}, QDir::Files, QDir::Name)) {
            const QString id = fi.completeBaseName();
            if (seen.contains(id))
                continue;
            seen.insert(id);  // an earlier dir's copy (even a hidden one) wins
            const Raw r = readRaw(fi.filePath());
            if (r.visible)
                out << r.entry;
        }
    }
    return out;
}

QString iconFile(const QString &icon, const QStringList &dataDirs)
{
    if (icon.isEmpty())
        return {};
    if (QFileInfo(icon).isAbsolute())
        return QFileInfo::exists(icon) ? icon : QString();
    static const QStringList sizes = {QStringLiteral("scalable"), QStringLiteral("256x256"), QStringLiteral("512x512"),
                                      QStringLiteral("1024x1024"), QStringLiteral("128x128"),
                                      QStringLiteral("96x96"), QStringLiteral("64x64"), QStringLiteral("48x48"), QStringLiteral("32x32")};
    for (const QString &dir : dataDirs) {
        for (const QString &size : sizes)
            for (const char *ext : {".svg", ".png"}) {
                const QString path = dir + QStringLiteral("/icons/hicolor/") + size + QStringLiteral("/apps/") + icon + QLatin1String(ext);
                if (QFileInfo::exists(path))
                    return path;
            }
        for (const char *ext : {".svg", ".png"}) {
            const QString path = dir + QStringLiteral("/pixmaps/") + icon + QLatin1String(ext);
            if (QFileInfo::exists(path))
                return path;
        }
    }
    return {};
}
