#include "vendorapps.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <algorithm>

#include "aptsources.h"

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
        // half an entry would give apt half a source
        if (a.app.isEmpty() || a.name.isEmpty() || a.vendor.isEmpty() || !packageName.match(a.package).hasMatch() || a.url.isEmpty()
            || a.suite.isEmpty() || a.component.isEmpty() || a.keyring.isEmpty())
            continue;
        a.keyring = keys.filePath(a.keyring);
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
} // namespace

bool isVendorPackage(const QString &package)
{
    const QList<VendorApp> all = vendorApps();
    return std::any_of(all.begin(), all.end(), [&](const VendorApp &v) { return v.package == package; });
}

QStringList sourcesGoneWith(const QString &package)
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
    return out;
}
