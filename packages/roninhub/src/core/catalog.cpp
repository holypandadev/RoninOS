#include "catalog.h"

#include <AppStreamQt/bundle.h>
#include <AppStreamQt/component.h>
#include <AppStreamQt/image.h>
#include <AppStreamQt/screenshot.h>
#include <AppStreamQt/developer.h>
#include <AppStreamQt/icon.h>
#include <AppStreamQt/launchable.h>
#include <AppStreamQt/pool.h>
#include <AppStreamQt/provided.h>
#include <AppStreamQt/release-list.h>
#include <AppStreamQt/release.h>

#include <QFileInfo>

#include "categories.h"

namespace {

QString mergeKey(const QString &id)
{
    return id.endsWith(QLatin1String(".desktop")) ? id.chopped(8) : id;
}

QString firstVersion(const AppStream::Component &c)
{
    const auto releases = c.releasesPlain();
    if (auto r = releases.indexSafe(0))
        return r->version();
    return {};
}

QString localIcon(const AppStream::Component &c)
{
    QString best;
    uint bestWidth = 0;
    for (const auto &icon : c.icons()) {
        if (!icon.url().isLocalFile())
            continue;
        if (best.isEmpty() || icon.width() > bestWidth) {
            best = icon.url().toLocalFile();
            bestWidth = icon.width();
        }
    }
    return best;
}

bool loadPool(AppStream::Pool &pool, const QStringList &dirs, QString *error)
{
    pool.setLoadStdDataLocations(false);
    pool.setFlags(AppStream::Pool::FlagNone);
    pool.resetExtraDataLocations();
    for (const auto &d : dirs)
        pool.addExtraDataLocation(d, AppStream::Metadata::FormatStyleCatalog);
    if (dirs.isEmpty())
        return true;
    if (!pool.load()) {
        *error = pool.lastError();
        return false;
    }
    return true;
}

// The screenshots an app page shows: images only, in order. "large" is the smallest image at
// least 1000 px wide (the source when none is), "small" the smallest at least 300 px wide.
QList<AppScreenshot> screenshotsOf(const AppStream::Component &c)
{
    QList<AppScreenshot> out;
    for (const auto &shot : c.screenshotsAll()) {
        if (shot.mediaKind() != AppStream::Screenshot::MediaKindImage)
            continue;
        const auto images = shot.images().isEmpty() ? shot.imagesAll() : shot.images();
        QString source, large, small;
        uint largeWidth = 0, smallWidth = 0;
        for (const auto &img : images) {
            const QString url = img.url().toString();
            if (url.isEmpty())
                continue;
            if (img.kind() == AppStream::Image::KindSource)
                source = url;
            const uint w = img.width();
            if (w >= 1000 && (largeWidth == 0 || w < largeWidth))
                large = url, largeWidth = w;
            if (w >= 300 && (smallWidth == 0 || w < smallWidth))
                small = url, smallWidth = w;
        }
        if (source.isEmpty() && !images.isEmpty())
            source = images.constFirst().url().toString();
        if (large.isEmpty())
            large = source;
        if (small.isEmpty())
            small = large;
        if (!large.isEmpty())
            out.append({large, small, shot.caption()});
    }
    return out;
}

} // namespace

bool Catalog::load(const QStringList &flatpakDirs, const QStringList &roninosDirs)
{
    m_apps.clear();
    m_index.clear();
    m_error.clear();

    auto entryFor = [this](const AppStream::Component &c, const QString &key) -> AppEntry & {
        auto it = m_index.constFind(key);
        if (it != m_index.constEnd())
            return m_apps[*it];
        AppEntry e;
        e.id = key;
        e.name = c.name();
        e.summary = c.summary();
        e.description = c.description();
        e.developer = c.developer().name();
        e.license = c.projectLicense();
        e.iconPath = localIcon(c);
        e.storeCategories = storeCategoriesFor(c.categories());
        e.keywords = c.searchTokens();
        e.isAddon = c.kind() == AppStream::Component::KindAddon;
        e.desktopId = c.launchable(AppStream::Launchable::KindDesktopId).entries().value(0);
        e.screenshots = screenshotsOf(c);
        m_index.insert(key, m_apps.size());
        m_apps.append(e);
        return m_apps.last();
    };

    // Flatpak apps first, one pool per remote: their metadata (newer, fuller) names the card.
    for (const auto &dir : flatpakDirs) {
        AppStream::Pool pool;
        if (!loadPool(pool, {dir}, &m_error))
            return false;
        // Flatpak writes origin="flatpak" for every remote; the prepared directory is named after it.
        QString dirRemote = QFileInfo(dir).fileName();
        if (dirRemote.startsWith(QLatin1String("flatpak-")))
            dirRemote = dirRemote.mid(8);
        for (const auto &c : pool.componentsByKind(AppStream::Component::KindDesktopApp).toList()) {
            const auto bundle = c.bundle(AppStream::Bundle::KindFlatpak);
            if (bundle.isEmpty())
                continue;
            AppEntry &e = entryFor(c, mergeKey(c.id()));
            AppPackage p;
            p.kind = AppPackage::Flatpak;
            p.ref = bundle.id();
            p.remote = (c.origin().isEmpty() || c.origin() == QLatin1String("flatpak")) ? dirRemote : c.origin();
            p.version = firstVersion(c);
            e.packages.append(p);
        }
    }

    if (roninosDirs.isEmpty())
        return true;
    AppStream::Pool roninosPool;
    if (!loadPool(roninosPool, roninosDirs, &m_error))
        return false;
    for (const auto &c : roninosPool.components().toList()) {
        if (c.kind() != AppStream::Component::KindDesktopApp && c.kind() != AppStream::Component::KindAddon)
            continue;
        if (c.packageNames().isEmpty())
            continue;
        QString key = mergeKey(c.id());
        if (!m_index.contains(key))
            for (const auto &provided : c.provided(AppStream::Provided::KindId).items())
                if (m_index.contains(mergeKey(provided))) {
                    key = mergeKey(provided);
                    break;
                }
        AppEntry &e = entryFor(c, key);
        if (e.iconPath.isEmpty())
            e.iconPath = localIcon(c);
        AppPackage p;
        p.kind = AppPackage::Deb;
        p.ref = c.packageNames().first();
        p.version = firstVersion(c);
        e.packages.append(p);
    }
    return true;
}

QList<AppEntry> Catalog::apps() const { return m_apps; }

QList<AppEntry> Catalog::search(const QString &text) const
{
    const QString t = text.trimmed();
    QList<AppEntry> out;
    if (t.isEmpty())
        return out;
    for (const auto &a : m_apps) {
        bool hit = a.name.contains(t, Qt::CaseInsensitive) || a.summary.contains(t, Qt::CaseInsensitive);
        for (const auto &k : a.keywords)
            hit = hit || k.compare(t, Qt::CaseInsensitive) == 0;
        if (hit)
            out << a;
    }
    return out;
}

QList<AppEntry> Catalog::inCategory(const QString &storeCategory) const
{
    QList<AppEntry> out;
    for (const auto &a : m_apps)
        if (a.storeCategories.contains(storeCategory))
            out << a;
    return out;
}

const AppEntry *Catalog::find(const QString &id) const
{
    auto it = m_index.constFind(mergeKey(id));
    return it == m_index.constEnd() ? nullptr : &m_apps[*it];
}

QSet<QString> Catalog::debAppPackages() const
{
    QSet<QString> out;
    for (const auto &a : m_apps)
        if (auto *d = a.package(AppPackage::Deb))
            out.insert(d->ref);
    return out;
}

void Catalog::markInstalled(const QSet<QString> &flatpakRefs, const QSet<QString> &debs)
{
    for (auto &a : m_apps)
        for (auto &p : a.packages)
            p.installed = p.kind == AppPackage::Flatpak ? flatpakRefs.contains(p.ref) : debs.contains(p.ref);
}
