#include <appstream.h>   // before Qt: GLib has names Qt makes macros of

#include "catalog.h"
#include "timing.h"

#include <AppStreamQt/bundle.h>
#include <AppStreamQt/component.h>
#include <AppStreamQt/image.h>
#include <AppStreamQt/screenshot.h>
#include <AppStreamQt/developer.h>
#include <AppStreamQt/icon.h>
#include <AppStreamQt/launchable.h>
#include <AppStreamQt/metadata.h>
#include <AppStreamQt/pool.h>
#include <AppStreamQt/provided.h>
#include <AppStreamQt/release-list.h>
#include <AppStreamQt/release.h>

#include <QDataStream>
#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QRegularExpression>
#include <QSaveFile>
#include <algorithm>

#include "categories.h"
#include "vendorapps.h"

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
    // Not pool.load(): when AppStream can't write its own copy of what it read (a full disk), it hands back an error
    // it has already freed, and reading its text took the helper and RoninHub down (27 Dec, appstream 1.0.5).
    // So the error is never read nor freed here. What was read is in memory all the same.
    // One folder to a pool: AppStream stops at the first it can't write its copy of, and the next would be left out.
    GError *unread = nullptr;
    if (as_pool_load(pool.cPtr(), nullptr, &unread) || !pool.components().isEmpty())
        return true;
    *error = QStringLiteral("AppStream couldn't read %1").arg(dirs.join(QLatin1String(", ")));
    return false;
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


// --- search ---

// Lower case without accents: "Café" matches "cafe".
QString fold(const QString &s)
{
    const QString d = s.normalized(QString::NormalizationForm_D);
    QString out;
    out.reserve(d.size());
    for (const QChar c : d)
        if (c.category() != QChar::Mark_NonSpacing)
            out += c;
    return out.toCaseFolded();
}

QStringList wordsOf(const QString &s)
{
    QStringList out;
    QString w;
    for (const QChar c : fold(s)) {
        if (c.isLetterOrNumber()) {
            w += c;
        } else if (!w.isEmpty()) {
            out << w;
            w.clear();
        }
    }
    if (!w.isEmpty())
        out << w;
    return out;
}

// Edits (insert, delete, change, swap two neighbours) from a to b, or max + 1 when more.
int editDistance(const QString &a, const QString &b, int max)
{
    constexpr qsizetype longest = 47;
    const qsizetype n = a.size(), m = b.size();
    if (qAbs(n - m) > max || n > longest || m > longest)
        return max + 1;
    int rows[3][longest + 1];
    int *prev2 = rows[0], *prev = rows[1], *cur = rows[2];
    for (qsizetype j = 0; j <= m; ++j)
        prev[j] = int(j);
    for (qsizetype i = 1; i <= n; ++i) {
        cur[0] = int(i);
        int rowBest = cur[0];
        for (qsizetype j = 1; j <= m; ++j) {
            const int cost = a[i - 1] == b[j - 1] ? 0 : 1;
            int v = std::min({prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost});
            if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1])
                v = std::min(v, prev2[j - 2] + 1);
            cur[j] = v;
            rowBest = std::min(rowBest, v);
        }
        if (rowBest > max)
            return max + 1;
        int *t = prev2;
        prev2 = prev;
        prev = cur;
        cur = t;
    }
    return prev[m];
}

// A typo: one edit in words of 4 to 7 letters, two from 8 letters on.
bool nearly(const QString &word, const QString &candidate)
{
    if (word.size() < 4)
        return false;
    const int max = word.size() >= 8 ? 2 : 1;
    return editDistance(word, candidate, max) <= max;
}

bool anyEquals(const QStringList &list, const QString &w)
{
    return std::any_of(list.cbegin(), list.cend(), [&](const QString &x) { return x == w; });
}
bool anyStartsWith(const QStringList &list, const QString &w)
{
    return std::any_of(list.cbegin(), list.cend(), [&](const QString &x) { return x.startsWith(w); });
}
bool anyNearly(const QStringList &list, const QString &w)
{
    return std::any_of(list.cbegin(), list.cend(), [&](const QString &x) { return nearly(w, x); });
}

constexpr quint32 cacheMagic = 0x52484334;  // "RHC4": with who publishes each app and what is new in it
constexpr qint32 cacheVersion = 1;

} // namespace

// --- cache --- (outside the anonymous namespace: QList's stream operators look them up there)

QDataStream &operator<<(QDataStream &s, const AppPackage &p)
{
    return s << qint32(p.kind) << p.ref << p.remote << p.version << p.downloadSize;
}
QDataStream &operator>>(QDataStream &s, AppPackage &p)
{
    qint32 kind = 0;
    s >> kind >> p.ref >> p.remote >> p.version >> p.downloadSize;
    p.kind = kind == AppPackage::Deb ? AppPackage::Deb : AppPackage::Flatpak;
    return s;
}
QDataStream &operator<<(QDataStream &s, const AppScreenshot &x) { return s << x.large << x.small << x.caption; }
QDataStream &operator>>(QDataStream &s, AppScreenshot &x) { return s >> x.large >> x.small >> x.caption; }
QDataStream &operator<<(QDataStream &s, const AppEntry &e)
{
    return s << e.id << e.name << e.summary << e.description << e.developer << e.license << e.iconPath << e.desktopId
             << e.storeCategories << e.keywords << e.isAddon << e.packages << e.screenshots
             << e.verified << e.makerSite << e.news << e.newsVersion << e.newsDate;
}
QDataStream &operator>>(QDataStream &s, AppEntry &e)
{
    return s >> e.id >> e.name >> e.summary >> e.description >> e.developer >> e.license >> e.iconPath >> e.desktopId
             >> e.storeCategories >> e.keywords >> e.isAddon >> e.packages >> e.screenshots
             >> e.verified >> e.makerSite >> e.news >> e.newsVersion >> e.newsDate;
}

QDataStream &operator<<(QDataStream &s, const AddonText &a) { return s << a.name << a.summary; }
QDataStream &operator>>(QDataStream &s, AddonText &a) { return s >> a.name >> a.summary; }

namespace {

// What the catalogue was read from: each AppStream file with its size and time, and RoninOS's icons,
// which are unpacked after its AppStream file is in (Flathub's come with theirs). And the language:
// names and summaries are kept in the one AppStream gave them in.
QByteArray sourceStamp(const QStringList &flatpakDirs, const QStringList &roninosDirs)
{
    QByteArray out = "v" + QByteArray::number(cacheVersion) + " language " + AppStream::Metadata().locale().toUtf8();
    auto add = [&out](const QStringList &dirs, const char *kind) {
        for (const auto &dir : dirs) {
            out += '\n';
            out += kind;
            out += dir.toUtf8();
            for (const char *sub : {"xml", "yaml"}) {
                QDir d(dir + QLatin1Char('/') + QLatin1String(sub));
                for (const auto &name : d.entryList(QDir::Files, QDir::Name)) {
                    const QFileInfo f(d.filePath(name));
                    out += '\n' + name.toUtf8() + ' ' + f.symLinkTarget().toUtf8() + ' ' + QByteArray::number(f.size()) + ' '
                           + QByteArray::number(f.lastModified().toMSecsSinceEpoch());
                }
            }
        }
    };
    add(flatpakDirs, "flatpak ");
    add(roninosDirs, "roninos ");
    for (const auto &dir : roninosDirs) {
        QStringList icons;
        QDirIterator it(dir + QStringLiteral("/icons"), QDir::Files, QDirIterator::Subdirectories | QDirIterator::FollowSymlinks);
        while (it.hasNext()) {
            const QFileInfo f(it.next());
            icons << f.filePath() + QLatin1Char(' ') + QString::number(f.size());
        }
        icons.sort();
        out += '\n' + icons.join(QLatin1Char('\n')).toUtf8();
    }
    return out;
}
} // namespace

bool Catalog::load(const QStringList &flatpakDirs, const QStringList &roninosDirs, const QString &cacheFile)
{
    m_fromCache = false;
    m_search.clear();
    if (cacheFile.isEmpty()) {
        const bool ok = parse(flatpakDirs, roninosDirs);
        addVendorApps();
        return ok;
    }
    const QByteArray stamp = sourceStamp(flatpakDirs, roninosDirs);
    if (readCache(cacheFile, stamp)) {
        m_fromCache = true;
    } else {
        timingMark(QStringLiteral("catalogue: no cache, parsing"));
        if (!parse(flatpakDirs, roninosDirs))
            return false;
        timingMark(QStringLiteral("catalogue: parse done"));
        writeCache(cacheFile, stamp);
        timingMark(QStringLiteral("catalogue: cache written"));
    }
    addVendorApps();   // never in the cache: the list changes with the package, not with AppStream's files
    searchIndex();  // here, on the loading thread, not on the first key typed
    timingMark(QStringLiteral("catalogue: search index built"));
    return true;
}

// The makers' own .debs, beside the Flatpak of the app Flathub's catalogue describes. An app Flathub
// doesn't have is described in the list itself; one it should have and isn't there has no page to
// show. An app RoninOS packages itself keeps RoninOS's.
void Catalog::addVendorApps()
{
    if (m_apps.isEmpty())
        return;   // nothing was read: a store of these few would pass for the whole one
    for (const VendorApp &v : vendorApps()) {
        if (!m_index.contains(v.app) && !v.page.summary.isEmpty()) {
            AppEntry e;
            e.id = v.app;
            e.name = v.name;
            e.summary = v.page.summary;
            e.description = safeDescription(v.page.description);
            e.developer = v.vendor;
            e.license = v.page.license;
            e.iconPath = v.page.icon;
            e.desktopId = v.page.desktopId;
            e.storeCategories = storeCategoriesFor(v.page.categories);
            e.keywords = v.page.keywords;
            m_index.insert(e.id, m_apps.size());
            m_apps.append(e);
        }
        const auto at = m_index.constFind(v.app);
        if (at == m_index.constEnd() || m_apps[*at].package(AppPackage::Deb))
            continue;
        AppPackage p;
        p.kind = AppPackage::Deb;
        p.ref = v.package;
        p.vendor = v.vendor;
        p.notice = v.notice;
        m_apps[*at].packages.append(p);
    }
}

bool Catalog::readCache(const QString &file, const QByteArray &stamp)
{
    QFile f(file);
    if (!f.open(QIODevice::ReadOnly))
        return false;
    QDataStream in(&f);
    in.setVersion(QDataStream::Qt_6_5);
    quint32 magic = 0;
    QByteArray savedStamp;
    QList<AppEntry> apps;
    QHash<QString, AddonText> addons;
    in >> magic;
    if (magic != cacheMagic)
        return false;
    in >> savedStamp;
    if (in.status() != QDataStream::Ok || savedStamp != stamp)
        return false;
    in >> apps >> addons;
    if (in.status() != QDataStream::Ok || !in.atEnd())
        return false;
    m_apps = apps;
    m_addons = addons;
    m_index.clear();
    m_error.clear();
    for (qsizetype i = 0; i < m_apps.size(); ++i)
        m_index.insert(m_apps[i].id, i);
    return true;
}

void Catalog::writeCache(const QString &file, const QByteArray &stamp) const
{
    QSaveFile f(file);
    if (!f.open(QIODevice::WriteOnly))
        return;
    QDataStream out(&f);
    out.setVersion(QDataStream::Qt_6_5);
    out << cacheMagic << stamp << m_apps << m_addons;
    if (out.status() == QDataStream::Ok)
        f.commit();
}

QString safeDescription(const QString &html)
{
    static const QRegularExpression tag(QStringLiteral("<(/?)([A-Za-z][A-Za-z0-9]*)[^>]*>"));
    static const QStringList allowed{QStringLiteral("p"), QStringLiteral("ul"), QStringLiteral("ol"), QStringLiteral("li"),
                                     QStringLiteral("em"), QStringLiteral("code")};
    QString out;
    qsizetype at = 0;
    for (auto it = tag.globalMatch(html); it.hasNext();) {
        const auto m = it.next();
        out += html.mid(at, m.capturedStart() - at);
        const QString name = m.captured(2).toLower();
        if (allowed.contains(name))
            out += QLatin1Char('<') + m.captured(1) + name + QLatin1Char('>');
        at = m.capturedEnd();
    }
    out += html.mid(at);
    return out;
}

bool Catalog::parse(const QStringList &flatpakDirs, const QStringList &roninosDirs)
{
    m_apps.clear();
    m_addons.clear();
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
        e.description = safeDescription(c.description());
        e.developer = c.developer().name();
        e.license = c.projectLicense();
        e.iconPath = localIcon(c);
        e.storeCategories = storeCategoriesFor(c.categories());
        e.keywords = c.searchTokens();
        e.isAddon = c.kind() == AppStream::Component::KindAddon;
        e.desktopId = c.launchable(AppStream::Launchable::KindDesktopId).entries().value(0);
        e.screenshots = screenshotsOf(c);
        if (const auto r = c.releasesPlain().indexSafe(0)) {
            e.news = safeDescription(r->description()).trimmed();
            e.newsVersion = r->version();
            if (r->timestamp().isValid())
                e.newsDate = r->timestamp().toSecsSinceEpoch();
        }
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
        const auto components = pool.componentsByKind(AppStream::Component::KindDesktopApp).toList();
        timingMark(QStringLiteral("catalogue: flatpak metadata read"));
        for (const auto &c : components) {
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
            if (c.customValue(QStringLiteral("flathub::verification::verified")) == QLatin1String("true")) {
                e.verified = true;
                e.makerSite = c.customValue(QStringLiteral("flathub::verification::website"));
            }
        }
        for (const auto &c : pool.componentsByKind(AppStream::Component::KindAddon).toList())
            if (!c.bundle(AppStream::Bundle::KindFlatpak).isEmpty() && !c.name().isEmpty())
                m_addons.insert(c.id(), {c.name(), c.summary()});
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

const QList<Catalog::Searchable> &Catalog::searchIndex() const
{
    if (m_search.size() == m_apps.size())
        return m_search;
    m_search.clear();
    m_search.reserve(m_apps.size());
    for (const auto &a : m_apps) {
        Searchable x;
        x.name = wordsOf(a.name).join(QLatin1Char(' '));
        x.nameWords = wordsOf(a.name);
        for (const auto &k : a.keywords)
            x.keywords << wordsOf(k);
        x.summaryWords = wordsOf(a.summary);
        static const QRegularExpression tags(QStringLiteral("<[^>]*>"));
        x.descriptionWords = wordsOf(QString(a.description).replace(tags, QStringLiteral(" ")));
        // the id's last part (com.valvesoftware.Steam: steam), the developer, the store categories
        x.otherWords = wordsOf(a.id.section(QLatin1Char('.'), -1)) + wordsOf(a.developer) + wordsOf(a.storeCategories.join(QLatin1Char(' ')));
        m_search << x;
    }
    return m_search;
}

// Every word of the text must match. Score: the app called that, then names that start with it,
// then a name word, then the summary, the developer and the category, then AppStream's search
// tokens and the description; the words together in the summary count extra. Only when
// nothing matches does a word with a typo match a name word or keyword ("spotfy": Spotify).
QList<AppEntry> Catalog::search(const QString &text) const
{
    const QStringList words = wordsOf(text);
    if (words.isEmpty())
        return {};
    QList<AppEntry> out = search(words, false);
    return out.isEmpty() ? search(words, true) : out;
}

QList<AppEntry> Catalog::search(const QStringList &words, bool typos) const
{
    QList<AppEntry> out;
    const QString whole = words.join(QLatin1Char(' '));
    const auto &index = searchIndex();
    struct Hit {
        int score;
        qsizetype i;
    };
    QList<Hit> hits;
    for (qsizetype i = 0; i < m_apps.size(); ++i) {
        const Searchable &x = index[i];
        int score = x.name == whole ? 1000 : x.name.startsWith(whole) ? 800 : 0;
        // several words together, as the summary says them
        if (words.size() > 1 && x.summaryWords.join(QLatin1Char(' ')).contains(whole))
            score += 300;
        bool all = true;
        for (const auto &w : words) {
            int best = 0;
            if (anyEquals(x.nameWords, w))
                best = 300;
            else if (anyStartsWith(x.nameWords, w))
                best = 200;
            else if (x.name.contains(w))
                best = 120;
            else if (anyStartsWith(x.summaryWords, w))
                best = 40;
            else if (anyStartsWith(x.otherWords, w))
                best = 20;
            // AppStream's search tokens: keywords and stemmed words from the whole text
            else if (anyStartsWith(x.keywords, w))
                best = 15;
            else if (anyStartsWith(x.descriptionWords, w))
                best = 10;
            else if (typos && anyNearly(x.nameWords, w))
                best = 30;
            else if (typos && anyNearly(x.keywords, w))
                best = 15;
            if (best == 0) {
                all = false;
                break;
            }
            score += best;
        }
        if (all)
            hits << Hit{score, i};
    }
    std::stable_sort(hits.begin(), hits.end(), [this](const Hit &a, const Hit &b) {
        if (a.score != b.score)
            return a.score > b.score;
        const AppEntry &x = m_apps[a.i], &y = m_apps[b.i];
        if (x.name.size() != y.name.size())
            return x.name.size() < y.name.size();
        return x.name.localeAwareCompare(y.name) < 0;
    });
    for (const auto &h : hits)
        out << m_apps[h.i];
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

QSet<QString> Catalog::roninosDebs() const
{
    QSet<QString> out;
    for (const auto &a : m_apps)
        if (auto *d = a.package(AppPackage::Deb); d && d->vendor.isEmpty())
            out.insert(d->ref);
    return out;
}

void Catalog::markInstalled(const QSet<QString> &flatpakRefs, const QSet<QString> &debs)
{
    // the search index follows m_apps by position; installed flags do not change it
    for (auto &a : m_apps)
        for (auto &p : a.packages)
            p.installed = p.kind == AppPackage::Flatpak ? flatpakRefs.contains(p.ref) : debs.contains(p.ref);
}
