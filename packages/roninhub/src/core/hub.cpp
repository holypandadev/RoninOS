#include "hub.h"

#include <algorithm>
#include <QCoreApplication>
#include <QEventLoop>
#include <QFile>
#include <QTimer>
#include <QFileInfo>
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
QString fileKey(const QString &path) { return QStringLiteral("file:") + path; }

QString fileKindName(FileKind k)
{
    switch (k) {
    case FileKind::Deb: return QStringLiteral("deb");
    case FileKind::FlatpakBundle: return QStringLiteral("flatpak");
    case FileKind::FlatpakRef: return QStringLiteral("flatpakref");
    case FileKind::AppImage: return QStringLiteral("appimage");
    default: return {};
    }
}

// The .desktop file a package installed, from dpkg's list of its files.
QString debDesktopFile(const QString &package)
{
    const QString info = qEnvironmentVariable("RONINHUB_DPKG_INFO", QStringLiteral("/var/lib/dpkg/info"));
    for (const QString &name : {package + QStringLiteral(".list"), package + QStringLiteral(":amd64.list")}) {
        QFile f(info + QLatin1Char('/') + name);
        if (!f.open(QIODevice::ReadOnly))
            continue;
        for (const QByteArray &line : f.readAll().split('\n'))
            if (line.startsWith("/usr/share/applications/") && line.endsWith(".desktop"))
                return QString::fromUtf8(line);
    }
    return {};
}

QString desktopName(const QString &file)
{
    QFile f(file);
    if (!file.isEmpty() && f.open(QIODevice::ReadOnly))
        for (const QByteArray &line : f.read(1 << 20).split('\n'))
            if (line.startsWith("Name="))
                return QString::fromUtf8(line.mid(5)).trimmed();
    return {};
}

} // namespace

Hub::Hub(IFlatpak *flatpak, IDebs *debs, Loader loader, QObject *parent)
    : QObject(parent), m_flatpak(flatpak), m_debs(debs), m_loader(std::move(loader)),
      m_discover(new AppListModel(this)), m_featuredModel(new AppListModel(this)), m_search(new AppListModel(this)), m_library(new AppListModel(this)),
      m_updates(new AppListModel(this)), m_featured(loadFeatured())
{
}

void Hub::settle(int ms)
{
    const auto pending = [this] {
        return (m_updatesWatcher && m_updatesWatcher->isRunning()) || (m_fileWatcher && m_fileWatcher->isRunning());
    };
    // Runs the event loop until nothing is pending, or for at most `limit` ms.
    const auto waitFor = [&](int limit) {
        if (!pending())
            return;
        QEventLoop loop;
        QTimer guard, poll;
        guard.setSingleShot(true);
        connect(&guard, &QTimer::timeout, &loop, &QEventLoop::quit);
        connect(&poll, &QTimer::timeout, &loop, [&] {
            if (!pending())
                loop.quit();
        });
        guard.start(limit);
        poll.start(20);
        loop.exec();
    };
    waitFor(ms);
    if (pending() && m_files) {
        // a server that sends a byte now and then: stop asking it
        m_files->cancelChecks();
        waitFor(10000);
    }
    // the watchers' finished() handlers are queued: deliver them
    QCoreApplication::sendPostedEvents();
    QCoreApplication::processEvents();
}

Hub::~Hub()
{
    // The update lists may still be loading on a worker thread that uses the backends.
    if (m_updatesWatcher && m_updatesWatcher->isRunning() && m_files)
        m_files->cancelChecks();
    if (m_updatesWatcher)
        m_updatesWatcher->waitForFinished();
    if (m_fileWatcher)
        m_fileWatcher->waitForFinished();
    delete m_files;
    delete m_machine;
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
    if (m_machine) {
        m_gpus = parseLspci(m_machine->lspci());
        m_secureBoot = secureBootOn(m_machine->secureBootVariable());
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
    // Discover never waits longer than this: it shows what there is, or says it can't load apps.
    // A refresh still running goes on, and its apps appear when it ends.
    if (!m_catalogDeadline) {
        m_catalogDeadline = new QTimer(this);
        m_catalogDeadline->setSingleShot(true);
        connect(m_catalogDeadline, &QTimer::timeout, this, [this] {
            if (m_state == QLatin1String("loading"))
                load();
        });
    }
    m_catalogDeadline->start(m_catalogTimeout);
    if (m_catalogRefreshing)
        return;
    m_catalogRefreshing = true;
    enqueue({catalogKey, [this] { return m_flatpak->refreshAppstream(); }, [this](bool) {
        enqueue({catalogKey, [this] { return m_debs->refresh(); }, [this](bool) {
            m_catalogRefreshing = false;
            m_catalogDeadline->stop();
            load();
        }});
    }});
}

void Hub::refreshInstalled()
{
    m_installedFlatpaks = m_flatpak->installedApps();
    m_appImages = m_files ? m_files->appImages() : QList<InstalledAppImage>{};
    m_fileDebs = m_debs->installedFromFiles();
    m_sources = m_debs->externalSources();
    const QSet<QString> appDebs = m_catalog.debAppPackages();
    m_installedDebs.clear();
    const auto all = m_debs->installed();
    m_driverPackages.clear();
    for (const QString &p : {QStringLiteral("roninos-nvidia"), QStringLiteral("roninos-nvidia-legacy")})
        if (all.contains(p))
            m_driverPackages.insert(p);
    for (auto it = all.cbegin(); it != all.cend(); ++it)
        if (appDebs.contains(it.key()) || m_fileDebs.contains(it.key()))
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
    for (const auto &f : m_installedFlatpaks) {
        add(f.id, AppPackage::Flatpak, f.version);
        if (!f.updatable)
            rows.last().summary = websiteUpdates();
    }
    for (const auto &a : m_catalog.apps())
        if (auto *d = a.package(AppPackage::Deb); d && m_installedDebs.contains(d->ref))
            add(a.id, AppPackage::Deb, m_installedDebs.value(d->ref));
    // .debs installed from downloaded files
    const QSet<QString> appDebs = m_catalog.debAppPackages();
    for (const QString &pkg : m_fileDebs.keys()) {
        if (appDebs.contains(pkg) || !m_installedDebs.contains(pkg))
            continue;
        AppListModel::Row r;
        r.appId = pkg;
        r.name = desktopName(debDesktopFile(pkg));
        if (r.name.isEmpty())
            r.name = pkg;
        r.kind = QStringLiteral("deb");
        r.kinds = {r.kind};
        r.version = m_installedDebs.value(pkg);
        r.installed = true;
        r.detail = QStringLiteral(".deb · installed from a file");
        r.summary = m_fileDebs.value(pkg).isEmpty() ? websiteUpdates() : QStringLiteral("Installed from a file");
        const auto job = m_jobs.value(pkg);
        r.status = job.first;
        r.percent = job.second;
        rows << r;
    }
    for (const auto &a : m_appImages) {
        AppListModel::Row r;
        r.appId = a.id;
        r.name = a.name.isEmpty() ? a.id : a.name;
        r.icon = a.icon;
        r.kind = QStringLiteral("appimage");
        r.kinds = {r.kind};
        r.version = a.version;
        r.installed = true;
        r.detail = QStringLiteral("AppImage");
        r.summary = a.updatable ? QStringLiteral("In your Applications folder") : websiteUpdates();
        const auto job = m_jobs.value(a.id);
        r.status = job.first;
        r.percent = job.second;
        rows << r;
    }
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
    QVariantList screenshots;
    for (const auto &shot : e->screenshots)
        screenshots << QVariantMap{{QStringLiteral("large"), shot.large}, {QStringLiteral("small"), shot.small}, {QStringLiteral("caption"), shot.caption}};
    const auto job = m_jobs.value(e->id);
    return {
        {QStringLiteral("id"), e->id},
        {QStringLiteral("screenshots"), screenshots},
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
    if (kind == QLatin1String("appimage")) {
        if (m_files)
            enqueue({id, [this, id]() -> Job * { return m_files->removeAppImage(id); }, [this](bool) { refreshInstalled(); }});
        return;
    }
    if (kind == QLatin1String("deb") && m_fileDebs.contains(id) && !m_catalog.debAppPackages().contains(id)) {
        enqueue({id, [this, id]() -> Job * { return m_debs->remove(id, id); }, [this](bool) { refreshInstalled(); }});
        return;
    }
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
    if (kind == QLatin1String("appimage")) {
        for (const auto &a : m_appImages)
            if (a.id == id)
                return QProcess::startDetached(a.path, {});
        return false;
    }
    const AppEntry *e = m_catalog.find(id);
    if (!e)
        return launchDesktopFile(debDesktopFile(id));  // a .deb installed from a file
    return launchDesktopFile(QStandardPaths::locate(QStandardPaths::ApplicationsLocation,
                                                    e->desktopId.isEmpty() ? e->id + QStringLiteral(".desktop") : e->desktopId));
}

bool Hub::launchDesktopFile(const QString &file) const
{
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
    IFiles *files = m_files;
    m_updatesWatcher->setFuture(QtConcurrent::run([fp, debs, files] {
        return UpdateLists{debs->upgrades(), fp->updates(), files ? files->appImageUpdates() : QStringList{}, debs->skippedSources()};
    }));
}

void Hub::applyUpdates(const UpdateLists &lists)
{
    m_upgrades = lists.system;
    m_systemUpgrades = int(m_upgrades.size());
    m_systemStaged = m_debs->staged();
    m_appImageUpdates = lists.appImages;
    m_skipped.clear();
    for (const auto &s : lists.skipped)
        m_skipped << skippedSentence(sourceName(s.file), s);
    QList<AppListModel::Row> rows;
    // Apps installed from downloaded .debs that update from their own apt source get rows of their
    // own; they are in the same batch and install at the same restart.
    QList<UpgradeInfo> system, external;
    for (const auto &u : m_upgrades)
        (m_fileDebs.value(u.name).isEmpty() ? system : external) << u;
    if (!system.isEmpty()) {
        AppListModel::Row r;
        r.appId = QStringLiteral("system");
        r.name = QStringLiteral("RoninOS system update");
        r.kind = QStringLiteral("deb");
        r.detail = system.size() == 1 ? QStringLiteral("1 system package") : QStringLiteral("%1 system packages").arg(system.size());
        for (const auto &u : system)
            r.size += u.size;
        r.status = m_systemStaged ? QStringLiteral("staged") : QString();
        r.group = QStringLiteral("system");
        rows << r;
    }
    for (const auto &u : external) {
        AppListModel::Row r;
        r.appId = u.name;
        r.name = desktopName(debDesktopFile(u.name));
        if (r.name.isEmpty())
            r.name = u.name;
        r.kind = QStringLiteral("deb");
        r.version = u.to;
        r.detail = QStringLiteral("From its own source · installs at restart");
        r.size = u.size;
        r.status = m_systemStaged ? QStringLiteral("staged") : QString();
        r.group = QStringLiteral("system");
        rows << r;
    }
    for (const QString &id : lists.appImages) {
        AppListModel::Row r;
        r.appId = id;
        r.name = id;
        for (const auto &a : m_appImages)
            if (a.id == id) {
                r.name = a.name.isEmpty() ? id : a.name;
                r.icon = a.icon;
            }
        r.kind = QStringLiteral("appimage");
        r.detail = QStringLiteral("App update · AppImage");
        r.group = QStringLiteral("apps");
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
        r.group = QStringLiteral("apps");
        rows << r;
    }
    m_updates->setRows(rows);
    emit updatesChanged();
}

int Hub::updateRowsIn(const QString &group) const
{
    return int(std::count_if(m_updates->rows().cbegin(), m_updates->rows().cend(), [&](const AppListModel::Row &r) { return r.group == group; }));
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
        const bool system = !m_upgrades.isEmpty() && !m_debs->staged();
        auto done = [this] {
            m_updatesState = QStringLiteral("done");
            refreshUpdateList();
        };
        // AppImages one by one, then the system batch; a failed one doesn't stop the rest.
        const QStringList images = m_files ? m_appImageUpdates : QStringList{};
        for (qsizetype i = 0; i < images.size(); ++i) {
            const QString id = images.at(i);
            const bool last = i == images.size() - 1 && !system;
            enqueue({id, [this, id]() -> Job * { return m_files->updateAppImage(id); }, [this, last, done](bool) {
                refreshInstalled();
                if (last)
                    done();
            }});
        }
        if (system)
            enqueue({QStringLiteral("system"), [this] { return m_debs->downloadUpgrades(); }, [done](bool) { done(); }});
        else if (images.isEmpty())
            done();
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
    if (key == fileKey(m_fileInfo.path))
        emit fileChanged();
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

void Hub::setMachine(IMachine *machine)
{
    delete m_machine;
    m_machine = machine;
}

namespace {
QString driverPackage(const QString &flavour) { return flavour == QLatin1String("nvidia") ? QStringLiteral("roninos-nvidia") : QStringLiteral("roninos-nvidia-legacy"); }
QString driverJobKey(int index) { return QStringLiteral("driver:%1").arg(index); }
} // namespace

QVariantList Hub::drivers() const
{
    QVariantList out;
    for (int i = 0; i < m_gpus.size(); ++i) {
        const Gpu &g = m_gpus[i];
        QString title = g.name, detail, state = QStringLiteral("in-use");
        bool recommended = false;
        if (g.vendor == QLatin1String("nvidia") && g.driver == QLatin1String("nvidia")) {
            title = QStringLiteral("NVIDIA driver");
            detail = QStringLiteral("For your %1").arg(g.name);
        } else if (g.vendor == QLatin1String("nvidia") && !g.flavour.isEmpty()) {
            title = QStringLiteral("NVIDIA driver");
            recommended = true;
            if (m_driverPackages.contains(driverPackage(g.flavour))) {
                state = QStringLiteral("restart");
                detail = QStringLiteral("Restart your PC to finish installing it");
            } else if (m_secureBoot) {
                state = QStringLiteral("secure-boot");
                detail = QStringLiteral("Turn off Secure Boot in your PC's settings to use it");
            } else {
                state = QStringLiteral("install");
                detail = QStringLiteral("For your %1 · better games and video").arg(g.name);
            }
        } else if (g.vendor == QLatin1String("nvidia")) {
            title = QStringLiteral("Basic driver");
            detail = QStringLiteral("%1 · no newer driver supports this card").arg(g.name);
        } else {
            detail = g.driver.isEmpty() ? QStringLiteral("Built-in driver") : QStringLiteral("Built-in driver (%1)").arg(g.driver);
        }
        const auto job = m_jobs.value(driverJobKey(i));
        out << QVariantMap{{QStringLiteral("title"), title},         {QStringLiteral("detail"), detail},
                           {QStringLiteral("state"), state},         {QStringLiteral("recommended"), recommended},
                           {QStringLiteral("vendor"), g.vendor},     {QStringLiteral("status"), job.first},
                           {QStringLiteral("percent"), job.second}};
    }
    return out;
}

void Hub::installDriver(int index)
{
    if (index < 0 || index >= m_gpus.size() || drivers().value(index).toMap().value(QStringLiteral("state")) != QLatin1String("install"))
        return;
    const QString flavour = m_gpus[index].flavour;
    enqueue({driverJobKey(index), [this, flavour]() -> Job * { return m_debs->installDriver(flavour); }, [this](bool) { refreshInstalled(); }});
}

void Hub::setFiles(IFiles *files)
{
    delete m_files;
    m_files = files;
}

QVariantMap Hub::file() const
{
    const FileInfo &f = m_fileInfo;
    const QString kind = fileKindName(f.kind);
    QStringList warnings{QStringLiteral("This app doesn't come from RoninOS. Only install apps from sites you trust.")};
    if (f.addsSource && f.kind != FileKind::AppImage)
        warnings << QStringLiteral("It also adds its own app source, so it will get updates from there.");
    if (f.kind == FileKind::AppImage)
        warnings << QStringLiteral("AppImages aren't sandboxed: it can read and change all your files.");
    QString typeLabel;
    if (f.kind == FileKind::Deb)
        typeLabel = QStringLiteral(".deb package");
    else if (f.kind == FileKind::FlatpakBundle || f.kind == FileKind::FlatpakRef)
        typeLabel = QStringLiteral("Flatpak");
    else if (f.kind == FileKind::AppImage || f.kind == FileKind::OldAppImage)
        typeLabel = QStringLiteral("AppImage");
    const auto job = m_jobs.value(fileKey(f.path));
    return {
        {QStringLiteral("path"), f.path},
        {QStringLiteral("fileName"), QFileInfo(f.path).fileName()},
        {QStringLiteral("state"), m_fileState},
        {QStringLiteral("kind"), kind},
        {QStringLiteral("typeLabel"), typeLabel},
        {QStringLiteral("id"), f.id},
        {QStringLiteral("name"), f.name.isEmpty() ? QFileInfo(f.path).fileName() : f.name},
        {QStringLiteral("version"), f.version},
        {QStringLiteral("summary"), f.summary},
        {QStringLiteral("publisher"), f.publisher},
        {QStringLiteral("icon"), f.iconPath},
        {QStringLiteral("size"), f.size},
        {QStringLiteral("pullsIn"), f.pullsIn},
        {QStringLiteral("permissions"), f.permissions},
        {QStringLiteral("warnings"), warnings},
        {QStringLiteral("note"), f.kind == FileKind::Deb ? QStringLiteral("Installing it asks for your password.") : QString()},
        {QStringLiteral("action"), f.kind == FileKind::AppImage ? QStringLiteral("Add to my apps") : QStringLiteral("Install")},
        {QStringLiteral("error"), f.error},
        {QStringLiteral("status"), job.first},
        {QStringLiteral("percent"), job.second},
        {QStringLiteral("installed"), m_fileInstalled},
    };
}

void Hub::openFile(const QString &path)
{
    m_fileInfo = FileInfo{};
    m_fileInfo.path = path;
    m_fileInstalled = false;
    m_fileState = QStringLiteral("checking");
    emit fileChanged();
    if (!m_files) {
        m_fileInfo.error = QStringLiteral("RoninHub can't install this kind of file.");
        m_fileState = QStringLiteral("error");
        emit fileChanged();
        return;
    }
    if (!m_fileWatcher) {
        m_fileWatcher = new QFutureWatcher<FileInfo>(this);
        connect(m_fileWatcher, &QFutureWatcher<FileInfo>::finished, this, [this] {
            const FileInfo info = m_fileWatcher->result();
            if (info.path != m_fileInfo.path)
                return;  // another file was opened meanwhile
            m_fileInfo = info;
            m_fileState = info.error.isEmpty() ? QStringLiteral("ready") : QStringLiteral("error");
            emit fileChanged();
        });
    }
    // Reading a .deb runs dpkg and apt; a .flatpakref asks its server: never on the UI thread.
    IFiles *files = m_files;
    if (m_fileWatcher->isRunning())
        m_fileWatcher->waitForFinished();
    m_fileWatcher->setFuture(QtConcurrent::run([files, path] { return files->inspect(path); }));
}

void Hub::installFile()
{
    if (m_fileState != QLatin1String("ready") || m_fileInstalled || !m_jobs.value(fileKey(m_fileInfo.path)).first.isEmpty())
        return;
    const FileInfo f = m_fileInfo;
    std::function<Job *()> start;
    switch (f.kind) {
    case FileKind::Deb:
        start = [this, f] { return m_debs->installFile(f.path, f.name); };
        break;
    case FileKind::FlatpakBundle:
        start = [this, f] { return m_flatpak->installBundle(f.path, f.name); };
        break;
    case FileKind::FlatpakRef:
        start = [this, f] { return m_flatpak->installRef(f.path, f.name); };
        break;
    case FileKind::AppImage:
        start = [this, f] { return m_files->addAppImage(f.path); };
        break;
    default:
        return;
    }
    enqueue({fileKey(f.path), start, [this, path = f.path](bool ok) {
        if (ok && path == m_fileInfo.path)
            m_fileInstalled = true;
        refreshInstalled();
        emit fileChanged();
    }});
}

QString Hub::websiteUpdates() { return QStringLiteral("Updates from the developer's website"); }

// The package that brought a source, else the source file's own name.
QString Hub::sourceName(const QString &file) const
{
    for (auto it = m_fileDebs.cbegin(); it != m_fileDebs.cend(); ++it)
        if (it.value().contains(file))
            return it.key();
    return sourceStem(file);
}

QVariantList Hub::sources() const
{
    QVariantList out;
    for (const auto &s : m_sources)
        out << QVariantMap{{QStringLiteral("file"), s.file}, {QStringLiteral("url"), s.url}, {QStringLiteral("name"), sourceName(s.file)}};
    return out;
}

void Hub::removeSource(const QString &file)
{
    enqueue({QStringLiteral("source:") + file, [this, file] { return m_debs->removeSource(file); }, [this](bool) { refreshInstalled(); }});
}

bool Hub::openInstalledFile()
{
    if (!m_fileInstalled)
        return false;
    switch (m_fileInfo.kind) {
    case FileKind::Deb:
        return open(m_fileInfo.id, QStringLiteral("deb"));
    case FileKind::FlatpakBundle:
    case FileKind::FlatpakRef:
        return open(m_fileInfo.id, QStringLiteral("flatpak"));
    case FileKind::AppImage:
        // added as <id>, or <id>-2 ... when that name was taken: the newest such
        for (auto it = m_appImages.crbegin(); it != m_appImages.crend(); ++it)
            if (it->id == m_fileInfo.id || it->id.startsWith(m_fileInfo.id + QLatin1Char('-')))
                return QProcess::startDetached(it->path, {});
        return false;
    default:
        return false;
    }
}
