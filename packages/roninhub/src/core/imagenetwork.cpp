#include "imagenetwork.h"

#include <QNetworkAccessManager>
#include <QAbstractNetworkCache>
#include <QNetworkDiskCache>
#include <QNetworkRequest>

namespace {
// Images never change under the same address on the store's servers: what is on disk is used
// without asking the network again.
class ImageNetwork : public QNetworkAccessManager
{
public:
    using QNetworkAccessManager::QNetworkAccessManager;

protected:
    QNetworkReply *createRequest(Operation op, const QNetworkRequest &original, QIODevice *data) override
    {
        QNetworkRequest request(original);
        // on disk: from there, even when the server said it would expire; not yet: from the network
        if (op == GetOperation && cache() && cache()->metaData(request.url()).isValid())
            request.setAttribute(QNetworkRequest::CacheLoadControlAttribute, QNetworkRequest::AlwaysCache);
        return QNetworkAccessManager::createRequest(op, request, data);
    }
};
} // namespace

QNetworkAccessManager *makeImageNetwork(QObject *parent, const QString &cacheDir)
{
    auto *nam = new ImageNetwork(parent);
    auto *cache = new QNetworkDiskCache(nam);
    cache->setCacheDirectory(cacheDir);
    cache->setMaximumCacheSize(qint64(150) * 1024 * 1024);
    nam->setCache(cache);
    return nam;
}
