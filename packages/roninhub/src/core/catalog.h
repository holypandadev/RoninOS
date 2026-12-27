#pragma once
#include <QHash>
#include <QSet>

#include "appentry.h"

// AppStream description markup only (p, ul, ol, li, em, code), without attributes: it is shown as styled text.
QString safeDescription(const QString &html);

class Catalog
{
public:
    // With a cache file, the parsed apps are kept there and read back while the AppStream
    // files they came from are unchanged.
    bool load(const QStringList &flatpakDirs, const QStringList &roninosDirs, const QString &cacheFile = {});
    bool loadedFromCache() const { return m_fromCache; }
    QList<AppEntry> apps() const;
    QList<AppEntry> search(const QString &text) const;
    QList<AppEntry> inCategory(const QString &storeCategory) const;
    const AppEntry *find(const QString &id) const;
    const QHash<QString, AddonText> &addons() const { return m_addons; }   // by id
    QSet<QString> debAppPackages() const;
    QSet<QString> roninosDebs() const;   // of those, the ones RoninOS's own source has, not a maker's
    // Apps matching every word of the text, best match first.
    // Sets AppPackage::installed from the installed Flatpak refs and deb package names.
    void markInstalled(const QSet<QString> &flatpakRefs, const QSet<QString> &debs);
    QString error() const { return m_error; }

private:
    bool parse(const QStringList &flatpakDirs, const QStringList &roninosDirs);
    void addVendorApps();
    QList<AppEntry> search(const QStringList &words, bool typos) const;
    bool readCache(const QString &file, const QByteArray &stamp);
    void writeCache(const QString &file, const QByteArray &stamp) const;
    // Folded text of each app for search, built on the first search.
    struct Searchable {
        QString name;
        QStringList nameWords, keywords, summaryWords, descriptionWords, otherWords;
    };
    const QList<Searchable> &searchIndex() const;

    QList<AppEntry> m_apps;
    QHash<QString, AddonText> m_addons;
    mutable QList<Searchable> m_search;
    bool m_fromCache = false;
    QHash<QString, qsizetype> m_index;
    QString m_error;
};
