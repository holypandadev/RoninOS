#include "hub.h"

#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QSettings>
#include <QStorageInfo>
#include <QtConcurrent/QtConcurrentRun>
#include <utility>
#include <QStandardPaths>

#include "categories.h"

namespace {

QString kindName(AppPackage::Kind k) { return k == AppPackage::Flatpak ? QStringLiteral("flatpak") : QStringLiteral("deb"); }
AppPackage::Kind kindFrom(const QString &k) { return k == QLatin1String("deb") ? AppPackage::Deb : AppPackage::Flatpak; }

QStringList loadFeatured()
{
    QFile f(qEnvironmentVariable("RONINHUB_FEATURED", QStringLiteral("/usr/share/roninhub/featured.json")));
    if (!f.open(QIODevice::ReadOnly))
        return {};
    QStringList out;
    for (const auto &v : QJsonDocument::fromJson(f.readAll()).object().value(QStringLiteral("popular")).toArray())
        out << v.toString();
    return out;
}

const QString updatesKey = QStringLiteral("updates");
const QString checkKey = QStringLiteral("check");
const QString catalogKey = QStringLiteral("catalog");

} // namespace

Hub::Hub(IFlatpak *flatpak, IDebs *debs, Loader loader, QObject *parent)
    : QObject(parent), m_flatpak(flatpak), m_debs(debs), m_loader(std::move(loader)),
      m_discover(new AppListModel(this)), m_featuredModel(new AppListModel(this)), m_search(new AppListModel(this)), m_library(new AppListModel(this)),
      m_updates(new AppListModel(this)), m_featured(loadFeatured())
{
}

Hub::~Hub()
{
    // The update lists may still be loading on a worker thread that uses the backends.
    if (m_updatesWatcher)
        m_updatesWatcher->waitForFinished();
    delete m_flatpak;
    // The real IDebs is a QObject child of nothing; fakes are plain objects.
    delete m_debs;
}

QStringList Hub::categories() const
{
    return {QStringLiteral("Games"), QStringLiteral("Create & Design"), QStringLiteral("Develop"), QStringLiteral("Office & Study"),
            QStringLiteral("Chat & Social"), QStringLiteral("Music & Video"), QStringLiteral("Utilities")};
}

void Hub::setState(const QString &s)
{
    if (s != m_state) {
        m_state = s;
        emit stateChanged();
    }
}

void Hub::setMessage(const QString &m)
{
    if (m != m_message) {
        m_message = m;
        emit messageChanged();
    }
}

void Hub::clearMessage() { setMessage({}); }

void Hub::load()
{
    setState(QStringLiteral("loading"));
    if (!m_loader(m_catalog)) {
        qWarning("catalogue: %s", qPrintable(m_catalog.error()));
        setState(QStringLiteral("error"));
        setMessage(QStringLiteral("Can't load apps right now. Check your internet connection."));
        return;
    }
    refreshInstalled();
    if (!m_searchText.isEmpty())
        search(m_searchText);
    setState(m_catalog.apps().isEmpty() ? QStringLiteral("empty") : QStringLiteral("ready"));
}

void Hub::start()
{
    load();
    refreshUpdateList();
    if (m_state == QLatin1String("empty"))
        retry();
}

void Hub::retry()
{
    setState(QStringLiteral("loading"));
    enqueue({catalogKey, [this] { return m_flatpak->refreshAppstream(); }, [this](bool) {
        enqueue({catalogKey, [this] { return m_debs->refresh(); }, [this](bool) { load(); }});
    }});
}

void Hub::refreshInstalled()
{
    m_installedFlatpaks = m_flatpak->installedApps();
    const QSet<QString> appDebs = m_catalog.debAppPackages();
    m_installedDebs.clear();
    const auto all = m_debs->installed();
    for (auto it = all.cbegin(); it != all.cend(); ++it)
        if (appDebs.contains(it.key()))
            m_installedDebs.insert(it.key(), it.value());
    QSet<QString> refs;
    for (const auto &f : m_installedFlatpaks)
        refs.insert(f.ref);
    m_catalog.markInstalled(refs, QSet<QString>(m_installedDebs.keyBegin(), m_installedDebs.keyEnd()));
    rebuildDiscover();
    rebuildLibrary();
    emit installedChanged();
    bump();
}

AppListModel::Row Hub::rowFor(const AppEntry &e) const
{
    AppListModel::Row r;
    r.appId = e.id;
    r.name = e.name;
    r.summary = e.summary;
    r.icon = e.iconPath;
    r.addon = e.isAddon;
    for (const auto &p : e.packages) {
        r.kinds << kindName(p.kind);
        r.installed = r.installed || p.installed;
    }
    const auto job = m_jobs.value(e.id);
    r.status = job.first;
    r.percent = job.second;
    return r;
}

void Hub::rebuildDiscover()
{
    QList<AppEntry> apps = m_category.isEmpty() ? m_catalog.apps() : m_catalog.inCategory(m_category);
    apps.removeIf([](const AppEntry &e) { return e.isAddon; });
    std::stable_sort(apps.begin(), apps.end(), [this](const AppEntry &a, const AppEntry &b) {
        const qsizetype ia = m_featured.indexOf(a.id), ib = m_featured.indexOf(b.id);
        if ((ia >= 0) != (ib >= 0))
            return ia >= 0;
        if (ia >= 0)
            return ia < ib;
        return a.name.localeAwareCompare(b.name) < 0;
    });
    QList<AppListModel::Row> rows, featured;
    for (const auto &a : apps)
        rows << rowFor(a);
    // On the home page the first two apps get the big cards; the grid starts after them.
    if (m_category.isEmpty() && rows.size() > 4)
        featured = {rows.takeFirst(), rows.takeFirst()};
    m_featuredModel->setRows(featured);
    m_discover->setRows(rows);
}

void Hub::rebuildLibrary()
{
    QList<AppListModel::Row> rows;
    auto add = [&](const QString &id, AppPackage::Kind kind, const QString &version) {
        const AppEntry *e = m_catalog.find(id);
        AppListModel::Row r = e ? rowFor(*e) : AppListModel::Row{};
        if (!e) {
            r.appId = id;
            r.name = id;
        }
        r.kind = kindName(kind);
        r.kinds = {r.kind};
        r.version = version;
        r.installed = true;
        r.detail = kind == AppPackage::Flatpak ? QStringLiteral("Flatpak") : QStringLiteral(".deb");
        rows << r;
    };
    for (const auto &f : m_installedFlatpaks)
        add(f.id, AppPackage::Flatpak, f.version);
    for (const auto &a : m_catalog.apps())
        if (auto *d = a.package(AppPackage::Deb); d && m_installedDebs.contains(d->ref))
            add(a.id, AppPackage::Deb, m_installedDebs.value(d->ref));
    std::stable_sort(rows.begin(), rows.end(), [](const auto &a, const auto &b) { return a.name.localeAwareCompare(b.name) < 0; });
    m_library->setRows(rows);
}

int Hub::installedApps() const
{
    int n = 0;
    for (const auto &r : m_library->rows())
        n += r.addon ? 0 : 1;
    return n;
}

int Hub::installedAddons() const { return int(m_library->rows().size()) - installedApps(); }

void Hub::search(const QString &text)
{
    m_searchText = text.trimmed();
    QList<AppListModel::Row> rows;
    for (const auto &a : m_catalog.search(m_searchText))
        rows << rowFor(a);
    m_search->setRows(rows);
}

void Hub::showCategory(const QString &category)
{
    if (category != m_category) {
        m_category = category;
        emit categoryChanged();
    }
    rebuildDiscover();
}

QVariantMap Hub::app(const QString &id) const
{
    const AppEntry *e = m_catalog.find(id);
    if (!e)
        return {};
    QVariantList packages;
    QString installedKind;
    for (const auto &p : e->packages) {
        const bool fp = p.kind == AppPackage::Flatpak;
        packages << QVariantMap{
            {QStringLiteral("kind"), kindName(p.kind)},
            {QStringLiteral("label"), fp ? QStringLiteral("Flatpak") : QStringLiteral("RoninOS package (.deb)")},
            {QStringLiteral("detail"), fp ? QStringLiteral("Newest version · can't affect the rest of your system")
                                          : QStringLiteral("Part of the system · updates with RoninOS")},
            {QStringLiteral("version"), p.version},
            {QStringLiteral("installed"), p.installed},
            {QStringLiteral("recommended"), fp},
        };
        if (p.installed && installedKind.isEmpty())
            installedKind = kindName(p.kind);
    }
    const auto job = m_jobs.value(e->id);
    return {
        {QStringLiteral("id"), e->id},
        {QStringLiteral("name"), e->name},
        {QStringLiteral("summary"), e->summary},
        {QStringLiteral("description"), e->description},
        {QStringLiteral("developer"), e->developer},
        {QStringLiteral("license"), e->license},
        {QStringLiteral("icon"), e->iconPath},
        {QStringLiteral("categories"), e->storeCategories},
        {QStringLiteral("isAddon"), e->isAddon},
        {QStringLiteral("packages"), packages},
        {QStringLiteral("preferredKind"), e->preferred() ? kindName(e->preferred()->kind) : QString()},
        {QStringLiteral("installedKind"), installedKind},
        {QStringLiteral("status"), job.first},
        {QStringLiteral("percent"), job.second},
    };
}

void Hub::install(const QString &id, const QString &kind)
{
    const AppEntry *e = m_catalog.find(id);
    if (!e || !e->package(kindFrom(kind)))
        return;
    const AppPackage p = *e->package(kindFrom(kind));
    const QString name = e->name;
    enqueue({id, [this, p, name]() -> Job * {
                 return p.kind == AppPackage::Flatpak ? m_flatpak->install(p.ref, p.remote, name) : m_debs->install(p.ref, name);
             },
             [this](bool) { refreshInstalled(); }});
}

void Hub::remove(const QString &id, const QString &kind)
{
    const AppEntry *e = m_catalog.find(id);
    if ((!e || !e->package(kindFrom(kind))) && kind == QLatin1String("flatpak")) {
        // Installed, but not in the catalogue (gone from its remote, or no catalogue yet): remove by its ref.
        for (const auto &f : m_installedFlatpaks)
            if (f.id == id) {
                const QString ref = f.ref;
                enqueue({id, [this, ref, id]() -> Job * { return m_flatpak->remove(ref, id); }, [this](bool) { refreshInstalled(); }});
                return;
            }
    }
    if (!e || !e->package(kindFrom(kind)))
        return;
    const AppPackage p = *e->package(kindFrom(kind));
    const QString name = e->name;
    enqueue({id, [this, p, name]() -> Job * {
                 return p.kind == AppPackage::Flatpak ? m_flatpak->remove(p.ref, name) : m_debs->remove(p.ref, name);
             },
             [this](bool) { refreshInstalled(); }});
}

bool Hub::open(const QString &id, const QString &kind)
{
    if (kind == QLatin1String("flatpak"))  // works for installed apps the catalogue doesn't know too
        return QProcess::startDetached(QStringLiteral("flatpak"), {QStringLiteral("run"), id});
    const AppEntry *e = m_catalog.find(id);
    if (!e)
        return false;
    const QString file = QStandardPaths::locate(QStandardPaths::ApplicationsLocation,
                                                e->desktopId.isEmpty() ? e->id + QStringLiteral(".desktop") : e->desktopId);
    if (file.isEmpty())
        return false;
    QSettings desktop(file, QSettings::IniFormat);
    QString exec = desktop.value(QStringLiteral("Desktop Entry/Exec")).toString();
    for (const char *code : {"%f", "%F", "%u", "%U", "%i", "%c", "%k"})
        exec.remove(QLatin1String(code));
    QStringList args = QProcess::splitCommand(exec.trimmed());
    if (args.isEmpty())
        return false;
    const QString program = args.takeFirst();
    return QProcess::startDetached(program, args);
}

void Hub::checkUpdates()
{
    m_updatesState = QStringLiteral("checking");
    emit updatesChanged();
    enqueue({checkKey, [this] { return m_debs->refresh(); }, [this](bool) {
        m_updatesState.clear();
        refreshUpdateList();
    }});
}

// Asking the helper and the Flatpak remotes can take seconds (or a network timeout); never on the UI thread.
void Hub::refreshUpdateList()
{
    if (m_updatesWatcher && m_updatesWatcher->isRunning()) {
        m_refreshAgain = true;
        return;
    }
    if (!m_updatesWatcher) {
        m_updatesWatcher = new QFutureWatcher<UpdateLists>(this);
        connect(m_updatesWatcher, &QFutureWatcher<UpdateLists>::finished, this, [this] {
            applyUpdates(m_updatesWatcher->result());
            if (std::exchange(m_refreshAgain, false))
                refreshUpdateList();
            else
                emit updatesRefreshed();
        });
    }
    IFlatpak *fp = m_flatpak;
    IDebs *debs = m_debs;
    m_updatesWatcher->setFuture(QtConcurrent::run([fp, debs] { return UpdateLists{debs->upgrades(), fp->updates()}; }));
}

void Hub::applyUpdates(const UpdateLists &lists)
{
    m_upgrades = lists.system;
    m_systemUpgrades = int(m_upgrades.size());
    m_systemStaged = m_debs->staged();
    QList<AppListModel::Row> rows;
    if (!m_upgrades.isEmpty()) {
        AppListModel::Row r;
        r.appId = QStringLiteral("system");
        r.name = QStringLiteral("RoninOS system update");
        r.kind = QStringLiteral("deb");
        r.detail = m_upgrades.size() == 1 ? QStringLiteral("1 system package") : QStringLiteral("%1 system packages").arg(m_upgrades.size());
        for (const auto &u : m_upgrades)
            r.size += u.size;
        r.status = m_systemStaged ? QStringLiteral("staged") : QString();
        rows << r;
    }
    for (const auto &u : lists.apps) {
        const AppEntry *e = m_catalog.find(u.id);
        AppListModel::Row r = e ? rowFor(*e) : AppListModel::Row{};
        if (!e) {
            r.appId = u.id;
            r.name = u.id;
        }
        r.kind = QStringLiteral("flatpak");
        r.detail = QStringLiteral("App update · Flatpak");
        rows << r;
    }
    m_updates->setRows(rows);
    emit updatesChanged();
}

qint64 Hub::updateSize() const
{
    qint64 total = 0;
    for (const auto &r : m_updates->rows())
        total += r.size;
    return total;
}

void Hub::updateAll()
{
    m_updatesState = QStringLiteral("updating");
    emit updatesChanged();
    enqueue({updatesKey, [this] { return m_flatpak->updateAll(); }, [this](bool) {
        refreshInstalled();
        if (m_upgrades.isEmpty() || m_debs->staged()) {
            m_updatesState = QStringLiteral("done");
            refreshUpdateList();
            return;
        }
        enqueue({QStringLiteral("system"), [this] { return m_debs->downloadUpgrades(); }, [this](bool) {
            m_updatesState = QStringLiteral("done");
            refreshUpdateList();
        }});
    }});
}

QString Hub::jobStatus(const QString &id) const { return m_jobs.value(id).first; }
int Hub::jobPercent(const QString &id) const { return m_jobs.value(id).second; }

void Hub::setJob(const QString &key, const QString &status, int percent, const QString &phase)
{
    if (status.isEmpty())
        m_jobs.remove(key);
    else
        m_jobs.insert(key, {status, percent});
    for (auto *m : {m_discover, m_featuredModel, m_search, m_library, m_updates})
        m->setJob(key, status, percent);
    bump();
    emit jobChanged(key, percent, phase, status);
}

void Hub::enqueue(const Pending &p)
{
    m_queue << p;
    setJob(p.key, QStringLiteral("waiting"), 0);
    if (m_running.isEmpty())
        runNext();
}

void Hub::runNext()
{
    if (!m_running.isEmpty())
        return;
    if (m_queue.isEmpty()) {
        emit idle();
        return;
    }
    const Pending p = m_queue.takeFirst();
    m_running = p.key;
    setJob(p.key, QStringLiteral("running"), 0);
    Job *job = p.start();
    connect(job, &Job::progress, this, [this, key = p.key](int percent, const QString &phase) {
        setJob(key, QStringLiteral("running"), percent, phase);
    });
    auto finish = [this, p, job](bool ok, const QString &message) {
        job->deleteLater();
        m_running.clear();
        setJob(p.key, QString(), 0);
        if (!ok && !message.isEmpty())
            setMessage(message);
        if (p.done)
            p.done(ok);
        emit jobFinished(p.key, ok, message);
        runNext();
    };
    if (job->isFinished())
        finish(job->ok(), job->message());
    else
        connect(job, &Job::finished, this, finish);
}

void Hub::bump()
{
    ++m_revision;
    emit revisionChanged();
}

QString Hub::osName() const
{
    QSettings release(qEnvironmentVariable("RONINHUB_OS_RELEASE", QStringLiteral("/etc/os-release")), QSettings::IniFormat);
    const QString name = release.value(QStringLiteral("PRETTY_NAME")).toString();
    return name.isEmpty() ? QStringLiteral("RoninOS") : name;
}

qint64 Hub::freeSpace() const { return QStorageInfo(QStringLiteral("/")).bytesAvailable(); }
