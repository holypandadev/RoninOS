#include "vendorapps.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>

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

QStringList shippedSources(const QString &package)
{
    QFile f(qEnvironmentVariable("RONINHUB_DPKG_INFO", QStringLiteral("/var/lib/dpkg/info")) + QLatin1Char('/') + package
            + QStringLiteral(".conffiles"));
    if (!f.open(QIODevice::ReadOnly))
        return {};
    QStringList out;
    for (const QString &line : QString::fromUtf8(f.readAll()).split(QLatin1Char('\n')))
        if (line.startsWith(QLatin1String("/etc/apt/sources.list.d/")))
            out << line;
    return out;
}
