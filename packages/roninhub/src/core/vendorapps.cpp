#include "vendorapps.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSet>
#include <algorithm>

#include "aptsources.h"
#include "dpkgstatus.h"
#include "sources.h"

QList<VendorApp> vendorApps()
{
    const QString file = qEnvironmentVariable("RONINHUB_VENDOR_APPS", QStringLiteral("/usr/share/roninhub/vendor-apps.json"));
    QFile f(file);
    if (!f.open(QIODevice::ReadOnly))
        return {};
    const QDir keys(QFileInfo(file).absolutePath() + QStringLiteral("/keys"));
    static const QRegularExpression packageName(QStringLiteral("\\A[a-z0-9][a-z0-9+.-]+\\z"));
    QList<VendorApp> out;
    for (const auto &v : QJsonDocument::fromJson(f.readAll()).object().value(QStringLiteral("apps")).toArray()) {
        const QJsonObject o = v.toObject();
        const auto text = [&o](const char *key) { return o.value(QLatin1String(key)).toString(); };
        VendorApp a{text("app"), text("name"), text("vendor"), text("package"), text("url"), text("suite"), text("component"), text("keyring")};
        // half an entry would give apt half a source; a suite that ends in "/" is a folder, which has no components
        if (a.app.isEmpty() || a.name.isEmpty() || a.vendor.isEmpty() || !packageName.match(a.package).hasMatch() || a.url.isEmpty()
            || a.suite.isEmpty() || a.component.isEmpty() != a.suite.endsWith(QLatin1Char('/')) || a.keyring.isEmpty())
            continue;
        a.keyring = keys.filePath(a.keyring);
        a.keyUrl = text("keyUrl");
        a.notice = text("notice");
        const QJsonObject page = o.value(QStringLiteral("page")).toObject();
        if (!page.isEmpty()) {
            const auto said = [&page](const char *key) { return page.value(QLatin1String(key)).toString(); };
            const auto list = [&page](const char *key) {
                QStringList out;
                for (const auto &s : page.value(QLatin1String(key)).toArray())
                    out << s.toString();
                return out;
            };
            a.page = {said("summary"), said("description"), said("license"), said("desktopId"),
                      QFileInfo(file).absolutePath() + QStringLiteral("/pages/") + said("icon"), list("categories"), list("keywords")};
        }
        bool named = true;
        for (const auto &n : o.value(QStringLiteral("needs")).toArray()) {
            a.needs << n.toString();
            named = named && packageName.match(a.needs.last()).hasMatch();
        }
        if (!named)
            continue;
        out << a;
    }
    return out;
}

namespace {
// One of dpkg's lists of a package's files, one path per line.
QStringList dpkgInfo(const QString &package, const char *which)
{
    QFile f(qEnvironmentVariable("RONINHUB_DPKG_INFO", QStringLiteral("/var/lib/dpkg/info")) + QLatin1Char('/') + package + QLatin1Char('.')
            + QLatin1String(which));
    return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()).split(QLatin1Char('\n'), Qt::SkipEmptyParts) : QStringList{};
}

QString root() { return qEnvironmentVariable("RONINHUB_ROOT"); }

QByteArray contents(const QString &path)
{
    QFile f(path);
    return f.open(QIODevice::ReadOnly) ? f.read(1 << 20) : QByteArray();
}

// apt's source files, by the path a source is known by, and what each says.
QHash<QString, QList<AptSource>> sourcesByFile()
{
    const QString given = qEnvironmentVariable("RONINHUB_SOURCES_DIR");
    const QString dir = given.isEmpty() ? QStringLiteral("/etc/apt/sources.list.d") : given;
    QHash<QString, QList<AptSource>> out;
    for (const QString &name : QDir(given.isEmpty() ? root() + dir : dir).entryList({QStringLiteral("*.list"), QStringLiteral("*.sources")}, QDir::Files)) {
        const QString file = dir + QLatin1Char('/') + name;
        out.insert(file, parseSourceFile(file, QString::fromUtf8(contents(given.isEmpty() ? root() + file : file))));
    }
    return out;
}
} // namespace

bool isVendorPackage(const QString &package)
{
    const QList<VendorApp> all = vendorApps();
    return std::any_of(all.begin(), all.end(), [&](const VendorApp &v) { return v.package == package; });
}

namespace {
// What apt brought for another package, as apt-mark showauto says it.
QSet<QString> broughtByApt()
{
    QSet<QString> out;
    QFile f(qEnvironmentVariable("RONINHUB_APT_STATES", QStringLiteral("/var/lib/apt/extended_states")));
    if (!f.open(QIODevice::ReadOnly))
        return out;
    QString package;
    for (const QByteArray &line : f.readAll().split('\n')) {
        if (line.startsWith("Package: "))
            package = QString::fromUtf8(line.mid(9)).trimmed();
        else if (line.trimmed() == "Auto-Installed: 1")
            out << package;
    }
    return out;
}
} // namespace

bool makersSourceIsShared(const QString &package, bool needsStay)
{
    const QList<VendorApp> all = vendorApps();
    const auto app = std::find_if(all.begin(), all.end(), [&](const VendorApp &v) { return v.package == package; });
    if (app == all.end())
        return false;
    QSet<QString> others = installedByArch(qEnvironmentVariable("RONINHUB_DPKG_STATUS", QStringLiteral("/var/lib/dpkg/status")));
    others.remove(package);
    if (!needsStay) {
        const QSet<QString> brought = broughtByApt();
        for (const QString &need : app->needs)
            if (brought.contains(need))
                others.remove(need);
    }
    const QDir lists(qEnvironmentVariable("RONINHUB_APT_LISTS", QStringLiteral("/var/lib/apt/lists")));
    const QString prefix = aptListPrefix(app->url);
    for (const QString &name : lists.entryList({prefix + QStringLiteral("*_Packages"), prefix + QStringLiteral("*_Packages.*")}, QDir::Files)) {
        const QByteArray text = aptListText(lists.filePath(name));
        if (text.isNull())   // nobody knows: a source too many does no harm, one too few leaves an app without updates
            return true;
        for (const QByteArray &line : text.split('\n'))
            if (line.startsWith("Package: ") && others.contains(QString::fromUtf8(line.mid(9)).trimmed()))
                return true;
    }
    return false;
}

QString sourcesFromBefore(const QString &package)
{
    return qEnvironmentVariable("RONINHUB_STATE_DIR", QStringLiteral("/var/lib/roninhub")) + QStringLiteral("/sources-from-before/") + package;
}

QStringList sourcesGoneWith(const QString &package, bool needsStay)
{
    const QStringList conffiles = dpkgInfo(package, "conffiles");
    const bool purged = isVendorPackage(package);
    const QStringList files = dpkgInfo(package, "list");
    QStringList out;
    for (const QString &file : conffiles) {
        if (!file.startsWith(QLatin1String("/etc/apt/sources.list.d/")))
            continue;
        QFile f(qEnvironmentVariable("RONINHUB_ROOT") + file);
        const QList<AptSource> sources = f.open(QIODevice::ReadOnly) ? parseSourceFile(file, QString::fromUtf8(f.read(1 << 20))) : QList<AptSource>{};
        if (purged || std::any_of(sources.begin(), sources.end(), [&](const AptSource &s) {
                return !s.keyring.isEmpty() && files.contains(s.keyring) && !conffiles.contains(s.keyring);
            }))
            out << file;
    }
    if (!purged || makersSourceIsShared(package, needsStay))
        return out;
    QString url;
    for (const VendorApp &v : vendorApps())
        if (v.package == package)
            url = v.url;
    const QStringList theirs = QString::fromUtf8(contents(sourcesFromBefore(package))).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
    const auto all = sourcesByFile();
    for (auto it = all.cbegin(); it != all.cend(); ++it)
        if (!out.contains(it.key()) && !theirs.contains(it.key()) && !it->isEmpty() && std::all_of(it->begin(), it->end(), [&url](const AptSource &s) { return sameSourceUrl(s.url, url); }))
            out << it.key();
    out.sort();
    return out;
}

QStringList keysGoneWith(const QString &package, const QStringList &sources)
{
    if (!isVendorPackage(package))
        return {};
    QStringList maybe;
    QSet<QString> named;
    const auto all = sourcesByFile();
    for (auto it = all.cbegin(); it != all.cend(); ++it)
        for (const AptSource &s : *it) {
            if (!sources.contains(it.key()))
                named << QDir::cleanPath(s.keyring);
            else if (s.keyring.startsWith(QLatin1String("/usr/share/keyrings/")) || s.keyring.startsWith(QLatin1String("/etc/apt/keyrings/"))
                     || s.keyring.startsWith(QLatin1String("/etc/apt/trusted.gpg.d/")))
                maybe << QDir::cleanPath(s.keyring);
        }
    maybe.removeDuplicates();
    maybe.removeIf([&named](const QString &k) { return named.contains(k); });
    if (maybe.isEmpty())
        return maybe;
    // a package's own file goes with that package, not here
    const QDir info(qEnvironmentVariable("RONINHUB_DPKG_INFO", QStringLiteral("/var/lib/dpkg/info")));
    for (const QString &name : info.entryList({QStringLiteral("*.list")}, QDir::Files)) {
        const QStringList files = dpkgInfo(name.chopped(5), "list");
        maybe.removeIf([&files](const QString &k) { return files.contains(k); });
    }
    maybe.sort();
    return maybe;
}
