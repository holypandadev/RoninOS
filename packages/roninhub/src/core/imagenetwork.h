#pragma once
#include <QString>

class QNetworkAccessManager;
class QObject;

// The network the window loads remote images with (screenshots): kept on disk in cacheDir and
// read from there first, so a screenshot seen once shows at once on the next launch.
QNetworkAccessManager *makeImageNetwork(QObject *parent, const QString &cacheDir);
