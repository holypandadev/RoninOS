#include "packagesize.h"

#include <QElapsedTimer>
#include <QEventLoop>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QTimer>

#include "sources.h"
#include "vendorapps.h"

PackageSize newestInList(const QByteArray &list, const QString &package)
{
    PackageSize best, size;
    QString newest, version, name, arch;
    const auto take = [&] {
        if (name == package && (arch == QLatin1String("amd64") || arch == QLatin1String("all")) && size.download > 0
            && (newest.isEmpty() || newerVersion(version, newest))) {
            newest = version;
            best = size;
        }
        size = {};
        version = name = arch = QString();
    };
    for (const QByteArray &raw : list.split('\n')) {
        if (raw.trimmed().isEmpty()) {
            take();
            continue;
        }
        if (raw.startsWith(' ') || raw.startsWith('\t'))
            continue;   // a field's continuation, never a field
        const qsizetype colon = raw.indexOf(':');
        const QByteArray field = raw.left(colon), value = colon < 0 ? QByteArray() : raw.mid(colon + 1).trimmed();
        if (field == "Package")
            name = QString::fromUtf8(value);
        else if (field == "Version")
            version = QString::fromUtf8(value);
        else if (field == "Architecture")
            arch = QString::fromUtf8(value);
        else if (field == "Size")
            size.download = value.toLongLong();
        else if (field == "Installed-Size")
            size.disk = value.toLongLong() * 1024;
    }
    take();
    return best;
}

QString makersListUrl(const VendorApp &app)
{
    QString url = app.url;
    while (url.endsWith(QLatin1Char('/')))
        url.chop(1);
    if (!app.component.isEmpty())
        return url + QStringLiteral("/dists/") + app.suite + QLatin1Char('/') + app.component + QStringLiteral("/binary-amd64/Packages");
    return url + (app.suite.startsWith(QLatin1Char('/')) ? QString() : QStringLiteral("/")) + app.suite + QStringLiteral("Packages");
}

PackageSize sizeFromMaker(const VendorApp &app, const std::atomic<bool> &stop)
{
    constexpr qsizetype most = 16 << 20;
    QNetworkAccessManager nam;
    QNetworkRequest request{QUrl(makersListUrl(app))};
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setHeader(QNetworkRequest::UserAgentHeader, QStringLiteral("RoninHub"));
    QNetworkReply *reply = nam.get(request);
    QByteArray list;
    QEventLoop loop;
    QObject::connect(reply, &QNetworkReply::readyRead, &loop, [&] {
        list += reply->readAll();
        if (list.size() > most)
            reply->abort();
    });
    QObject::connect(reply, &QNetworkReply::finished, &loop, &QEventLoop::quit);
    QElapsedTimer since;
    since.start();
    QTimer watch;
    QObject::connect(&watch, &QTimer::timeout, reply, [&] {
        if (stop || since.hasExpired(10000))
            reply->abort();
    });
    watch.start(50);
    if (!reply->isFinished())
        loop.exec();
    watch.stop();
    list += reply->readAll();
    const bool ok = reply->error() == QNetworkReply::NoError && list.size() <= most;
    delete reply;
    return ok ? newestInList(list, app.package) : PackageSize{};
}

QHash<QString, qint64> downloadsIn(const QByteArray &uris)
{
    QHash<QString, qint64> out;
    for (const QByteArray &line : uris.split('\n')) {
        // 'http://.../krita_5.2.9_amd64.deb' krita_1%3a5.2.9_amd64.deb 325656 SHA256:...
        const QList<QByteArray> words = line.simplified().split(' ');
        const QList<QByteArray> file = words.value(1).split('_');
        if (!line.startsWith('\'') || file.size() != 3 || !file[2].endsWith(".deb"))
            continue;
        const QByteArray arch = file[2].chopped(4);
        out.insert(QString::fromUtf8(arch == "amd64" || arch == "all" ? file[0] : file[0] + ':' + arch), words.value(2).toLongLong());
    }
    return out;
}

qint64 diskIn(const QByteArray &shown)
{
    qint64 out = 0;
    for (const QByteArray &line : shown.split('\n'))
        if (line.startsWith("Installed-Size:"))
            out += line.mid(15).trimmed().toLongLong() * 1024;
    return out;
}
