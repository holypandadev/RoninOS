#include "hub.h"
#include "dpkgstatus.h"
#include "filewatch.h"
#include "aptsources.h"

#include <QNetworkInformation>
#include "timing.h"
#include <QDir>
#include <QDateTime>
#include <QSaveFile>

#include <algorithm>
#include <QCoreApplication>
#include <QEventLoop>
#include <QFile>
#include <QTimer>
#include <memory>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPointer>
#include <QProcess>
#include <QRegularExpression>
#include <QStorageInfo>
#include <QtConcurrent/QtConcurrentRun>
#include <utility>
#include <QStandardPaths>

#include "categories.h"
#include "desktopentries.h"
#include "vendorapps.h"
#include "storetext.h"
#include <QLocale>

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

// A launcher the app menu hides (NoDisplay=true), such as Papers' print previewer.
static bool hiddenLauncher(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly))
        return false;
    for (const QByteArray &line : f.readAll().split('\n'))
        if (line.trimmed() == "NoDisplay=true")
            return true;
    return false;
}

// The .desktop file a package installed, from dpkg's list of its files: the first one the app
// menu shows (a package such as gnome-disk-utility also installs a hidden one, listed first).
QString debDesktopFile(const QString &package)
{
    const QString info = qEnvironmentVariable("RONINHUB_DPKG_INFO", QStringLiteral("/var/lib/dpkg/info"));
    QString first;
    for (const QString &name : {package + QStringLiteral(".list"), package + QStringLiteral(":amd64.list")}) {
        QFile f(info + QLatin1Char('/') + name);
        if (!f.open(QIODevice::ReadOnly))
            continue;
        for (const QByteArray &line : f.readAll().split('\n'))
            if (line.startsWith("/usr/share/applications/") && line.endsWith(".desktop")) {
                QString path = QString::fromUtf8(line);
                if (!QFileInfo::exists(path)) {
                    // the same launcher in the data dirs (XDG_DATA_DIRS)
                    const QString found = QStandardPaths::locate(QStandardPaths::ApplicationsLocation, QFileInfo(path).fileName());
                    if (!found.isEmpty())
                        path = found;
                }
                if (first.isEmpty())
                    first = path;
                if (!hiddenLauncher(path))
                    return path;
            }
    }
    return first;
}

// Apps installed from downloaded files: the name and icon their file showed, kept for the Library.
QString fileAppsDir()
{
    return QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation) + QStringLiteral("/roninhub/apps-from-files");
}

void rememberFileApp(const FileInfo &f)
{
    if (f.id.isEmpty() || f.id.contains(QLatin1Char('/')))
        return;
    const QString dir = fileAppsDir();
    QDir().mkpath(dir);
    QFile name(dir + QLatin1Char('/') + f.id + QStringLiteral(".name"));
    if (name.open(QIODevice::WriteOnly | QIODevice::Truncate))
        name.write(f.name.toUtf8());
    if (f.iconPath.isEmpty())
        return;
    for (const char *ext : {".png", ".svg"})
        QFile::remove(dir + QLatin1Char('/') + f.id + QLatin1String(ext));
    QFile::copy(f.iconPath, dir + QLatin1Char('/') + f.id + QLatin1Char('.') + QFileInfo(f.iconPath).suffix());
}

QPair<QString, QString> fileApp(const QString &id)
{
    const QString dir = fileAppsDir();
    QFile name(dir + QLatin1Char('/') + id + QStringLiteral(".name"));
    if (!name.open(QIODevice::ReadOnly))
        return {};
    QString icon;
    for (const char *ext : {".png", ".svg"})
        if (QFileInfo::exists(dir + QLatin1Char('/') + id + QLatin1String(ext)))
            icon = dir + QLatin1Char('/') + id + QLatin1String(ext);
    return {QString::fromUtf8(name.read(4096)).trimmed(), icon};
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

// The icon a package's launcher names, as the desktop shows it.
QString launcherIcon(const QString &package)
{
    const QString launcher = debDesktopFile(package);
    return launcher.isEmpty() ? QString()
                              : iconFile(readDesktopEntry(launcher).icon, QStandardPaths::standardLocations(QStandardPaths::GenericDataLocation));
}

// The store's icon; for an installed RoninOS app it has none for, the launcher's.
QString iconOf(const AppEntry &e)
{
    if (e.iconPath.isEmpty())
        for (const auto &p : e.packages)
            if (p.kind == AppPackage::Deb && p.installed)
                return launcherIcon(p.ref);
    return e.iconPath;
}

// Everything installed and its versions, to tell whether anything changed.
QStringList installedNow(const QList<InstalledFlatpak> &flatpaks, const QHash<QString, QString> &debs)
{
    QStringList all;
    for (const InstalledFlatpak &f : flatpaks)
        all << f.ref + QLatin1Char(' ') + f.version + QLatin1Char(' ') + f.disk + QLatin1Char(f.user ? 'u' : 's') + QLatin1Char(f.available ? '+' : '-');
    for (auto it = debs.cbegin(); it != debs.cend(); ++it)
        all << it.key() + QLatin1Char('=') + it.value();
    all.sort();
    return all;
}

} // namespace

Hub::Hub(IFlatpak *flatpak, IDebs *debs, Loader loader, QObject *parent)
    : QObject(parent), m_flatpak(flatpak), m_debs(debs), m_loader(std::move(loader)),
      m_discover(new AppListModel(this)), m_search(new AppListModel(this)), m_library(new AppListModel(this)),
      m_updates(new AppListModel(this)), m_featured(loadFeatured()),
      m_protected(protectedPackageList()),
      m_preinstalled(preinstalledPackageList() - m_protected)
{
}

void Hub::settle(int ms)
{
    const auto pending = [this] {
        return m_firmwareReading || (m_updatesWatcher && m_updatesWatcher->isRunning()) || (m_fileWatcher && m_fileWatcher->isRunning())
            || (m_planWatcher && m_planWatcher->isRunning());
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
    m_sizeStop = true;   // first: it goes while the others are waited for
    m_sizeThreads.clear();
    m_sizeThreads.waitForDone();
    if (m_loadWatcher)
        m_loadWatcher->waitForFinished();
    if (m_addonWatcher)
        m_addonWatcher->waitForFinished();
    if (m_detailsWatcher)
        m_detailsWatcher->waitForFinished();
    for (auto *w : std::as_const(m_bringing))
        w->waitForFinished();
    // The update lists may still be loading on a worker thread that uses the backends.
    if (m_updatesWatcher && m_updatesWatcher->isRunning() && m_files)
        m_files->cancelChecks();
    if (m_updatesWatcher)
        m_updatesWatcher->waitForFinished();
    if (m_firmwareWatcher)
        m_firmwareWatcher->waitForFinished();
    if (m_fileWatcher)
        m_fileWatcher->waitForFinished();
    delete m_files;
    delete m_machine;
    delete m_firmware;
    delete m_notifier;
    delete m_commands;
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
    Catalog catalog;
    const bool ok = m_loader(catalog);
    useCatalog(std::move(catalog), ok);
}

void Hub::loadInBackground()
{
    timingMark(QStringLiteral("catalogue: load starts"));
    if (m_loadWatcher && m_loadWatcher->isRunning()) {
        m_loadAgain = true;
        return;
    }
    // Apps already shown stay while a newer catalogue is read.
    if (m_state != QLatin1String("ready"))
        setState(QStringLiteral("loading"));
    if (!m_loadWatcher) {
        m_loadWatcher = new QFutureWatcher<Loaded>(this);
        connect(m_loadWatcher, &QFutureWatcher<Loaded>::finished, this, [this] {
            Loaded result = m_loadWatcher->result();
            timingMark(QStringLiteral("catalogue: read"));
            useCatalog(std::move(result.catalog), result.ok);
            if (m_loadAgain) {
                m_loadAgain = false;
                loadInBackground();
            } else if (m_retryIfEmpty) {
                m_retryIfEmpty = false;
                if (m_state == QLatin1String("empty"))
                    retry();
                else if (!hasFlatpakApps())
                    fetchCatalogue();  // a fresh install: RoninOS's apps stay shown meanwhile
            }
        });
    }
    const Loader loader = m_loader;
    m_loadWatcher->setFuture(QtConcurrent::run([loader] {
        Loaded r;
        r.ok = loader(r.catalog);
        return r;
    }));
}

namespace {
QString driverPackage(const QString &flavour) { return flavour == QLatin1String("nvidia") ? QStringLiteral("roninos-nvidia") : QStringLiteral("roninos-nvidia-legacy"); }
// The driver branches a card runs, its own first: Turing, Ampere and Ada run 620 (open kernel
// modules) and 580 (proprietary); Blackwell and unnamed newer cards only the open ones; Maxwell,
// Pascal and Volta only 580.
QStringList driverChoices(const Gpu &g)
{
    if (g.flavour == QLatin1String("nvidia") && !g.chip.isEmpty() && !g.chip.startsWith(QLatin1String("GB")))
        return {QStringLiteral("nvidia"), QStringLiteral("nvidia-legacy")};
    return g.flavour.isEmpty() ? QStringList{} : QStringList{g.flavour};
}
QString modulesOf(const QString &flavour)
{
    return flavour == QLatin1String("nvidia") ? QStringLiteral(" (open kernel modules)") : QStringLiteral(" (proprietary kernel modules)");
}
// The NVIDIA version a RoninOS driver package installs: its own version without the epoch and the
// packaging suffix ("620.70.10+4" -> "620.70.10").
QString nvidiaVersionOf(const QString &candidate)
{
    QString v = candidate.section(QLatin1Char(':'), -1);
    const qsizetype end = v.indexOf(QRegularExpression(QStringLiteral("[+~-]")));
    return end < 0 ? v : v.left(end);
}
}  // namespace

void Hub::useCatalog(Catalog catalog, bool ok)
{
    // Where what the stores publish is kept, the person's folder and the system's: with no room there, nothing can be read
    const bool full = folderFull({QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation), QDir::homePath(),
                                  qEnvironmentVariable("RONINHUB_APT_LISTS", QStringLiteral("/var/lib/apt/lists"))});
    const QString problem = full ? kNoRoom : QStringLiteral("Check your internet connection.");
    if (std::exchange(m_loadProblem, problem) != problem)
        emit loadProblemChanged();
    if (!ok) {
        qWarning("catalogue: %s", qPrintable(catalog.error()));
        if (!m_catalog.apps().isEmpty()) {
            setState(QStringLiteral("ready"));
            return;   // the apps shown stay
        }
        setState(QStringLiteral("error"));
        setMessage(QStringLiteral("Can't load apps right now. ") + m_loadProblem);
        return;
    }
    // Read while Flathub's part was being replaced: it is not there for a moment.
    const bool hadFlatpaks = hasFlatpakApps();
    std::swap(m_catalog, catalog);
    if (m_detailsOf != m_detailsWanted)
        updateDetails();   // an app page opened before the catalogue was in
    readDebSize();
    if (hadFlatpaks && !hasFlatpakApps()) {
        qWarning("catalogue: Flathub's apps are missing; keeping the ones shown");
        std::swap(m_catalog, catalog);
    }
    if (m_machine) {
        m_gpus = parseLspci(m_machine->lspci());
        m_secureBoot = secureBootOn(m_machine->secureBootVariable());
        m_nvidiaVersion = m_machine->nvidiaVersion();
        m_driverThisBoot.clear();
        for (const QString &p : {QStringLiteral("roninos-nvidia"), QStringLiteral("roninos-nvidia-legacy")})
            if (m_machine->installedThisBoot(p))
                m_driverThisBoot.insert(p);
        m_driverAvailable.clear();
        m_driverVersion.clear();
        for (const Gpu &g : std::as_const(m_gpus))
            for (const QString &f : driverChoices(g))
                if (!m_driverAvailable.contains(driverPackage(f))) {
                    const QString candidate = m_debs->candidate(driverPackage(f));
                    m_driverAvailable.insert(driverPackage(f), !candidate.isEmpty());
                    m_driverVersion.insert(driverPackage(f), nvidiaVersionOf(candidate));
                }
    }
    refreshInstalled();
    setState(m_catalog.apps().isEmpty() ? QStringLiteral("empty") : QStringLiteral("ready"));
}

void Hub::start()
{
    // An empty catalogue, or one without Flathub's apps (a first start), fetches one once the load says so.
    m_retryIfEmpty = true;
    loadInBackground();
    refreshUpdateList();
}

bool Hub::hasFlatpakApps() const
{
    const auto apps = m_catalog.apps();
    return std::any_of(apps.begin(), apps.end(), [](const AppEntry &a) { return a.package(AppPackage::Flatpak) != nullptr; });
}

void Hub::retry()
{
    setState(QStringLiteral("loading"));
    fetchCatalogue();
}

void Hub::fetchCatalogue()
{
    // Discover never waits longer than this: it shows what there is, or says it can't load apps.
    // A refresh still running goes on, and its apps appear when it ends.
    if (!m_catalogDeadline) {
        m_catalogDeadline = new QTimer(this);
        m_catalogDeadline->setSingleShot(true);
        connect(m_catalogDeadline, &QTimer::timeout, this, [this] {
            if (m_state == QLatin1String("loading"))
                loadInBackground();
        });
    }
    m_catalogDeadline->start(m_catalogTimeout);
    if (m_catalogRefreshing)
        return;
    m_catalogRefreshing = true;
    // Flathub's apps show as soon as its catalogue is in; the system's package lists
    // (RoninOS's own apps) follow when their refresh ends.
    enqueue({catalogKey, [this] { return m_flatpak->refreshAppstream(); }, [this](bool) {
        loadInBackground();
        enqueue({catalogKey, [this] { return m_debs->refresh(); }, [this](bool) {
            m_catalogRefreshing = false;
            m_catalogDeadline->stop();
            loadInBackground();
        }});
    }});
}

void Hub::watchInstalled(const QString &root, const QStringList &files, int settleMs)
{
    auto *settled = new QTimer(this);
    settled->setSingleShot(true);
    settled->setInterval(settleMs);
    connect(new FileWatch(root, files, this), &FileWatch::changed, settled, qOverload<>(&QTimer::start));
    connect(settled, &QTimer::timeout, this, [this, settled] {
        if (busy() || m_state == QLatin1String("loading")) {   // each of its own jobs ends with a look anyway
            settled->start();
            return;
        }
        if (installedNow(m_flatpak->installedApps(), m_debs->installed()) == m_installedSeen)
            return;
        refreshInstalled();
        if (m_listKnown)
            refreshUpdateList();   // what was updated in a terminal is no update any more
    });
}

void Hub::updatesFoundElsewhere()
{
    m_firmwareKnown = false;   // it may be a firmware: read here at this window's own checks only
    m_foundElsewhere = true;
    if (!busy())   // else once it isn't
        refreshUpdateList();
}

void Hub::refreshInstalled()
{
    m_installedFlatpaks = m_flatpak->installedApps();
    m_appImages = m_files ? m_files->appImages() : QList<InstalledAppImage>{};
    m_fileDebs = m_debs->installedFromFiles();
    m_added = m_debs->addedPrograms();
    m_byArch = m_debs->installedByArch();
    m_sources = m_debs->externalSources();
    const QSet<QString> appDebs = m_catalog.debAppPackages();
    m_installedDebs.clear();
    const auto all = m_debs->installed();
    m_installedSeen = installedNow(m_installedFlatpaks, all);
    m_driverPackages.clear();
    for (const QString &p : {QStringLiteral("roninos-nvidia"), QStringLiteral("roninos-nvidia-legacy")})
        if (all.contains(p))
            m_driverPackages.insert(p);
    // a kept failure ends once the driver is installed and in use, however it got there (review of
    // audit 2026-12-16, sixth)
    readDriverFailed();   // the helper's mark, also from another user's RoninHub
    // either branch of the card installed and in use: an old failure of the other one is over too
    // (review 20 Dec: 580 working showed 620's old failure)
    for (const Gpu &g : std::as_const(m_gpus)) {
        if (g.driver != QLatin1String("nvidia") || g.flavour.isEmpty())
            continue;
        const QStringList choices = driverChoices(g);
        bool in = false;
        for (const QString &f : choices)
            in = in || m_driverPackages.contains(driverPackage(f));
        if (in)
            for (const QString &f : choices)
                m_driverFailed.remove(driverPackage(f));
    }
    for (auto it = all.cbegin(); it != all.cend(); ++it)
        if (appDebs.contains(it.key()) || m_fileDebs.contains(it.key()) || m_preinstalled.contains(it.key()))
            m_installedDebs.insert(it.key(), it.value());
    QSet<QString> refs;
    for (const auto &f : m_installedFlatpaks)
        refs.insert(f.ref);
    m_catalog.markInstalled(refs, QSet<QString>(m_installedDebs.keyBegin(), m_installedDebs.keyEnd()));
    rebuildDiscover();
    if (!m_searchText.isEmpty())
        search(m_searchText);
    rebuildLibrary();
    // the file's page says "installed" until what it installed is removed
    if (m_fileInstalled) {
        if (fileIsThere()) {
            m_fileSeen = true;
        } else if (m_fileSeen) {
            m_fileInstalled = m_fileSeen = false;
            emit fileChanged();
        }
    }
    emit installedChanged();
    bump();
    updateAddons();
}

namespace {
// These do nothing in an app until it is told to use them; Flatpak keeps that per app.
QString addonSwitch(const QString &addonId)
{
    static const QHash<QString, QString> all{{QStringLiteral("org.freedesktop.Platform.VulkanLayer.MangoHud"), QStringLiteral("MANGOHUD")},
                                             {QStringLiteral("org.freedesktop.Platform.VulkanLayer.vkBasalt"), QStringLiteral("ENABLE_VKBASALT")},
                                             {QStringLiteral("org.freedesktop.Platform.VulkanLayer.OBSVkCapture"), QStringLiteral("OBS_VKCAPTURE")}};
    return all.value(addonId);
}

// The runtime's are shared by every app on it: one is this app's only when it is on here.
QList<FlatpakAddon> addonsInUse(const IFlatpak *fp, const InstalledFlatpak &app, bool games)
{
    QList<FlatpakAddon> all = fp->addons(app, games);
    for (FlatpakAddon &a : all) {
        a.present = a.installed;
        const QString name = addonSwitch(a.id);
        a.wanted = !name.isEmpty() && fp->appVariable(app.id, name) == QLatin1String("1");
        a.installed = a.present && (a.wanted || a.automatic || name.isEmpty());
    }
    return all;
}
} // namespace

void Hub::readAddons(const QString &appId)
{
    if (appId == m_addonsWanted)
        return;
    m_addonsWanted = appId;
    updateAddons();
}

// Again after everything installed or removed: an app's update can ask for another version of them.
void Hub::updateAddons()
{
    if (m_addonWatcher && m_addonWatcher->isRunning()) {
        m_addonsAgain = true;
        return;
    }
    const auto app = std::find_if(m_installedFlatpaks.begin(), m_installedFlatpaks.end(),
                                  [this](const InstalledFlatpak &f) { return f.id == m_addonsWanted && f.available; });
    if (app == m_installedFlatpaks.end()) {
        if (!m_addons.isEmpty()) {
            m_addons.clear();
            m_addonsOf.clear();
            bump();
        }
        return;
    }
    if (!m_addonWatcher) {
        m_addonWatcher = new QFutureWatcher<QList<FlatpakAddon>>(this);
        connect(m_addonWatcher, &QFutureWatcher<QList<FlatpakAddon>>::finished, this, [this] {
            if (m_addonsReading == m_addonsWanted) {
                m_addonsOf = m_addonsReading;
                m_addons = m_addonWatcher->result();
                bump();
            }
            if (std::exchange(m_addonsAgain, false))
                updateAddons();
        });
    }
    m_addonsReading = app->id;
    const AppEntry *e = m_catalog.find(app->id);
    const bool games = e && e->storeCategories.contains(QStringLiteral("Games"));
    m_addonWatcher->setFuture(QtConcurrent::run([fp = m_flatpak, installed = *app, games] { return addonsInUse(fp, installed, games); }));
}

void Hub::readDetails(const QString &appId)
{
    if (appId != m_detailsWanted || (m_detailsOf == appId && !m_details.known)) {   // not on its way, nor read already
        m_detailsWanted = appId;
        updateDetails();
    }
    readDebSize();
}

void Hub::readDebSize()
{
    const AppEntry *e = m_catalog.find(m_detailsWanted);
    const AppPackage *p = e ? e->package(AppPackage::Deb) : nullptr;
    if (!p || p->installed || m_debSizes.contains(p->ref) || m_sizeReads.contains(p->ref))
        return;
    auto *watcher = new QFutureWatcher<PackageSize>(this);
    m_sizeReads.insert(p->ref);
    m_sizeThreads.setMaxThreadCount(2);
    connect(watcher, &QFutureWatcher<PackageSize>::finished, this, [this, watcher, package = p->ref] {
        m_sizeReads.remove(package);
        watcher->deleteLater();
        const PackageSize size = watcher->result();
        if (size.download <= 0)
            return;   // no connection: asked again when a page opens
        m_debSizes.insert(package, size);
        bump();
    });
    watcher->setFuture(QtConcurrent::run(&m_sizeThreads, [debs = m_debs, package = p->ref, stop = &m_sizeStop] { return debs->packageSize(package, *stop); }));
}

void Hub::updateDetails()
{
    if (m_detailsWatcher && m_detailsWatcher->isRunning()) {
        m_detailsAgain = true;   // the one wanted now is read when this one ends
        return;
    }
    const AppEntry *e = m_catalog.find(m_detailsWanted);
    const AppPackage *p = e ? e->package(AppPackage::Flatpak) : nullptr;
    if (!p)
        return;
    if (!m_detailsWatcher) {
        m_detailsWatcher = new QFutureWatcher<StoreDetails>(this);
        connect(m_detailsWatcher, &QFutureWatcher<StoreDetails>::finished, this, [this] {
            if (std::exchange(m_detailsAgain, false) || m_detailsReading != m_detailsWanted) {
                updateDetails();
                return;
            }
            const StoreDetails read = m_detailsWatcher->result();
            if (!read.known && m_detailsOf == m_detailsReading && m_details.known)
                return;   // the connection went: what was read stays
            m_detailsOf = m_detailsReading;
            m_details = read;
            bump();
        });
    }
    m_detailsReading = m_detailsWanted;
    m_detailsWatcher->setFuture(QtConcurrent::run([fp = m_flatpak, ref = p->ref, remote = p->remote] { return fp->details(ref, remote); }));
}

QVariantMap Hub::details(const QString &appId) const
{
    if (appId.isEmpty() || appId != m_detailsOf)
        return {};
    return {{QStringLiteral("known"), m_details.known}, {QStringLiteral("download"), m_details.download}, {QStringLiteral("permissions"), m_details.permissions}};
}

// In the store's words only when it says no more than that: a renamed app says what it is called now.
QVariantMap Hub::endOfLifeOf(const QString &id) const
{
    const auto at = std::find_if(m_endOfLife.cbegin(), m_endOfLife.cend(), [&id](const EndOfLife &e) { return e.id == id; });
    if (at == m_endOfLife.cend())
        return {};
    const AppEntry *next = at->replacement.isEmpty() || at->replacement == id ? nullptr : m_catalog.find(at->replacement);
    QString text = QStringLiteral("It still works, but it gets no more updates.");
    if (next)
        text = next->name == installedLook(id).first ? QStringLiteral("A new %1 takes its place. Install it to keep getting updates.").arg(next->name)
                                                     : QStringLiteral("It continues as %1. Install that one to keep getting updates.").arg(next->name);
    else if (const QString why = at->reason.simplified(); !why.isEmpty() && why.size() < 300 && !why.contains(QLatin1String("flathub"), Qt::CaseInsensitive))
        text += QStringLiteral(" The reason given: \u201c%1\u201d").arg(why);
    return {{QStringLiteral("id"), id}, {QStringLiteral("text"), text}, {QStringLiteral("replacement"), next ? next->id : QString()},
            {QStringLiteral("replacementName"), next ? next->name : QString()}};
}

QVariantList Hub::abandoned() const
{
    QVariantList out;
    for (const auto &f : m_installedFlatpaks) {
        QVariantMap m = endOfLifeOf(f.id);
        if (m.isEmpty())
            continue;
        QString name = f.id;
        for (const auto &r : m_library->rows())
            if (r.appId == f.id && r.kind == QLatin1String("flatpak"))
                name = r.name;
        m.insert(QStringLiteral("name"), name);
        out << m;
    }
    return out;
}

QString Hub::addonName(const QString &addonId) const { return m_catalog.addons().value(addonId).name; }

QVariantList Hub::addons(const QString &appId) const
{
    QVariantList out;
    if (appId != m_addonsOf)
        return out;
    for (const FlatpakAddon &a : m_addons) {
        const AddonText text = m_catalog.addons().value(a.id);
        if (text.name.isEmpty())   // drivers, translations, debug files: Flatpak's own business
            continue;
        const auto job = m_jobs.value(a.id);
        out << QVariantMap{{QStringLiteral("id"), a.id},
                           {QStringLiteral("name"), text.name},
                           {QStringLiteral("summary"), text.summary},
                           {QStringLiteral("installed"), a.installed},
                           {QStringLiteral("automatic"), a.automatic},
                           {QStringLiteral("status"), job.first},
                           {QStringLiteral("percent"), job.second}};
    }
    std::stable_sort(out.begin(), out.end(), [](const QVariant &a, const QVariant &b) {
        return a.toMap().value(QStringLiteral("name")).toString().localeAwareCompare(b.toMap().value(QStringLiteral("name")).toString()) < 0;
    });
    return out;
}

const FlatpakAddon *Hub::addon(const QString &appId, const QString &addonId) const
{
    if (appId == m_addonsOf && !addonName(addonId).isEmpty() && m_jobs.value(addonId).first.isEmpty())
        for (const FlatpakAddon &a : m_addons)
            if (a.id == addonId)
                return &a;
    return nullptr;
}

// What goes with the .deb of an app (Steam): Debian packages of RoninHub's list. Nothing turns one on for
// every game; its page has the line for each one's launch options.
QVariantList Hub::programAddons(const QString &appId) const
{
    QVariantList out;
    const AppEntry *e = m_catalog.find(appId);
    const AppPackage *deb = e ? e->package(AppPackage::Deb) : nullptr;
    if (!deb || !m_installedDebs.contains(deb->ref))
        return out;
    for (const ExtraPackage &p : m_extras) {
        if (p.app != appId)
            continue;
        const auto job = m_jobs.value(p.package);
        const QStringList all = QStringList{p.package} + p.also;
        const bool installed = std::all_of(all.begin(), all.end(), [this](const QString &one) { return m_byArch.contains(one); });
        out << QVariantMap{{QStringLiteral("id"), p.package}, {QStringLiteral("name"), p.name}, {QStringLiteral("summary"), p.summary},
                           {QStringLiteral("installed"), installed},
                           {QStringLiteral("automatic"), installed && !m_added.contains(p.package)},   // RoninOS's, or the person's own
                           {QStringLiteral("launch"), p.launch}, {QStringLiteral("note"), p.note},
                           {QStringLiteral("status"), job.first}, {QStringLiteral("percent"), job.second}};
    }
    return out;
}

void Hub::changeProgramAddon(const QString &appId, const QString &package, bool install)
{
    if (!jobStatus(package).isEmpty())   // a second click before the button goes
        return;
    for (const QVariant &v : programAddons(appId)) {
        const QVariantMap a = v.toMap();
        if (a.value(QStringLiteral("id")).toString() != package || a.value(QStringLiteral("installed")).toBool() == install
            || (!install && a.value(QStringLiteral("automatic")).toBool()))
            continue;
        const QString name = a.value(QStringLiteral("name")).toString();
        Pending job{package, [this, package, name, install] { return install ? m_debs->install(package, name) : m_debs->remove(package, name); },
                    [this](bool) { refreshInstalled(); }, {}, {}, {}, {}};
        if (install) {
            job.doneTitle = QStringLiteral("%1 is installed").arg(name);
            job.failTitle = QStringLiteral("Couldn't install %1").arg(name);
            job.page = QStringLiteral("app");
            job.app = appId;
        }
        enqueue(job);
    }
}

void Hub::installAddon(const QString &appId, const QString &addonId)
{
    if (!jobStatus(addonId).isEmpty())   // a second click before the button goes
        return;
    const FlatpakAddon *a = addon(appId, addonId);
    if (!a || a->installed)
        return;
    const QString name = addonName(addonId), variable = addonSwitch(addonId);
    if (a->present) {   // another app brought it
        m_flatpak->setAppVariable(appId, variable, QStringLiteral("1"));
        refreshInstalled();
        return;
    }
    // always on the main disk: every app finds it there, one on another disk too
    Pending job{addonId, [this, a = *a, name] { return m_flatpak->install(a.ref, a.remote, name, {}); }, [this, appId, variable](bool ok) {
        if (ok && !variable.isEmpty())
            m_flatpak->setAppVariable(appId, variable, QStringLiteral("1"));
        refreshInstalled();
    }, {}, {}, {}, {}};
    job.doneTitle = QStringLiteral("%1 is installed").arg(name);
    job.failTitle = QStringLiteral("Couldn't install %1").arg(name);
    job.page = QStringLiteral("app");
    job.app = appId;
    enqueue(job);
}

// An updated app can move to a newer platform, which takes another version of its add-ons: the ones it
// was using come again by themselves.
void Hub::bringAddonsBack()
{
    QList<InstalledFlatpak> apps;
    for (const InstalledFlatpak &f : std::as_const(m_installedFlatpaks))
        for (const char *id : {"MangoHud", "vkBasalt", "OBSVkCapture"})
            if (f.available && m_flatpak->appVariable(f.id, addonSwitch(QStringLiteral("org.freedesktop.Platform.VulkanLayer.") + QLatin1String(id))) == QLatin1String("1")) {
                apps << f;
                break;
            }
    if (apps.isEmpty())
        return;
    auto *watcher = new QFutureWatcher<QList<FlatpakAddon>>(this);
    m_bringing << watcher;
    connect(watcher, &QFutureWatcher<QList<FlatpakAddon>>::finished, this, [this, watcher] {
        QStringList asked;
        for (const FlatpakAddon &a : watcher->result())
            if (a.wanted && !a.present && !asked.contains(a.ref)) {
                asked << a.ref;
                enqueue({a.id, [this, a] { return m_flatpak->install(a.ref, a.remote, addonName(a.id), {}); }, [this](bool) { refreshInstalled(); }, {}, {}, {}, {}});
            }
        m_bringing.removeOne(watcher);
        watcher->deleteLater();
    });
    watcher->setFuture(QtConcurrent::run([fp = m_flatpak, apps] {
        QList<FlatpakAddon> all;
        for (const InstalledFlatpak &f : apps)
            all << addonsInUse(fp, f, true);
        return all;
    }));
}

void Hub::removeAddon(const QString &appId, const QString &addonId)
{
    if (!jobStatus(addonId).isEmpty())
        return;
    const FlatpakAddon *a = addon(appId, addonId);
    if (!a || !a->installed || a->automatic)
        return;
    if (const QString variable = addonSwitch(addonId); !variable.isEmpty()) {
        m_flatpak->setAppVariable(appId, variable, {});
        if (std::any_of(m_installedFlatpaks.begin(), m_installedFlatpaks.end(),
                        [&](const InstalledFlatpak &f) { return m_flatpak->appVariable(f.id, variable) == QLatin1String("1"); })) {
            refreshInstalled();   // another app still uses it
            return;
        }
    }
    enqueue({addonId, [this, a = *a, name = addonName(addonId)] { return m_flatpak->remove(a.ref, name); }, [this](bool) { refreshInstalled(); }});
}

void Hub::installPrograms(const QStringList &packages, std::function<void(bool ok)> done)
{
    if (packages.isEmpty()) {
        refreshInstalled();
        done(true);
        return;
    }
    const QString package = packages.first();
    enqueue({package, [this, package] { return m_debs->install(package, package); },
             [this, rest = packages.mid(1), done = std::move(done)](bool ok) {
                 if (ok)
                     installPrograms(rest, done);
                 else
                     done(false);
             }, {}, {}, QStringLiteral("extras"), {}});
}

QSet<QString> Hub::removablePrograms(const QString &passwdFile) const
{
    const QHash<QString, QStringList> added = m_debs->addedPrograms();
    if (added.isEmpty() || sharedPc(passwdFile))
        return {};
    QSet<QString> out;
    const QSet<QString> here = installedPackages();
    for (const ExtraPackage &p : m_extras)
        if (p.app.isEmpty() && added.contains(p.package) && here.contains(p.package))
            out.insert(p.package);
    return out;
}

void Hub::removePrograms(const QStringList &packages, std::function<void(const QStringList &gone)> done, const QStringList &gone)
{
    if (packages.isEmpty()) {
        refreshInstalled();
        done(gone);
        return;
    }
    const QString package = packages.first();
    enqueue({package, [this, package] { return m_debs->remove(package, package); },
             [this, package, gone, rest = packages.mid(1), done = std::move(done)](bool ok) {
                 // no password given, or taken back: that is the answer for the rest too
                 const bool stop = !ok && (m_doneRefusal == QLatin1String("NotAllowed") || m_doneCancelled);
                 removePrograms(stop ? QStringList{} : rest, done, ok ? gone + QStringList{package} : gone);
             }, {}, {}, QStringLiteral("extras"), {}});
}

QSet<QString> Hub::installedPackages() const
{
    const auto all = m_debs->installed();
    return QSet<QString>(all.keyBegin(), all.keyEnd());
}

AppListModel::Row Hub::rowFor(const AppEntry &e) const
{
    AppListModel::Row r;
    r.appId = e.id;
    r.name = e.name;
    r.summary = e.summary;
    r.icon = iconOf(e);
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
    QList<AppEntry> apps = m_catalog.apps();
    apps.removeIf([](const AppEntry &e) { return e.isAddon; });
    // NVIDIA's own apps (its settings panel) are of no use without an NVIDIA card
    const bool nvidiaCard = std::any_of(m_gpus.begin(), m_gpus.end(), [](const Gpu &g) { return g.vendor == QLatin1String("nvidia"); });
    if (!nvidiaCard)
        apps.removeIf([](const AppEntry &e) {
            if (e.id.contains(QLatin1String("nvidia"), Qt::CaseInsensitive))
                return true;
            return std::any_of(e.packages.begin(), e.packages.end(), [](const AppPackage &p) {
                return p.kind == AppPackage::Deb && p.ref.startsWith(QLatin1String("nvidia"));
            });
        });
    std::stable_sort(apps.begin(), apps.end(), [this](const AppEntry &a, const AppEntry &b) {
        const qsizetype ia = m_featured.indexOf(a.id), ib = m_featured.indexOf(b.id);
        if ((ia >= 0) != (ib >= 0))
            return ia >= 0;
        if (ia >= 0)
            return ia < ib;
        return a.name.localeAwareCompare(b.name) < 0;
    });
    // The first two apps get the banner, whatever category is chosen; the grid of all apps starts
    // after them, a category's lists all of its own.
    QStringList banner;
    if (apps.size() > 4)
        banner = {apps.at(0).id, apps.at(1).id};
    if (m_category.isEmpty())
        apps.remove(0, banner.size());
    else
        apps.removeIf([this](const AppEntry &e) { return !e.storeCategories.contains(m_category); });
    QList<AppListModel::Row> rows;
    for (const auto &a : apps)
        rows << rowFor(a);
    if (banner != m_banner) {
        m_banner = banner;
        emit featuredChanged();
    }
    m_discover->setRows(rows);
    timingMark(QStringLiteral("discover: %1 apps in the model").arg(rows.size()));
}

// The name and icon of an installed Flatpak the catalogue hasn't got: its file's, or those it brought itself.
QPair<QString, QString> Hub::installedLook(const QString &id) const
{
    QPair<QString, QString> look = fileApp(id);
    for (const auto &f : m_installedFlatpaks)
        if (f.id == id) {
            if (look.first.isEmpty())
                look.first = f.name;
            if (look.second.isEmpty())
                look.second = f.icon;
        }
    if (look.first.isEmpty())
        look.first = id;
    return look;
}

void Hub::rebuildLibrary()
{
    QList<AppListModel::Row> rows;
    auto add = [&](const QString &id, AppPackage::Kind kind, const QString &version) {
        const AppEntry *e = m_catalog.find(id);
        AppListModel::Row r = e ? rowFor(*e) : AppListModel::Row{};
        if (!e) {
            const auto [name, icon] = installedLook(id);
            r.appId = id;
            r.name = name;
            r.icon = icon;
        }
        r.kind = kindName(kind);
        r.kinds = {r.kind};
        r.version = version;
        r.installed = true;
        r.detail = kind == AppPackage::Flatpak ? QStringLiteral("Flatpak") : QStringLiteral(".deb");
        r.removable = removable(id, kindName(kind));
        rows << r;
    };
    for (const auto &f : m_installedFlatpaks) {
        add(f.id, AppPackage::Flatpak, f.version);
        if (!f.disk.isEmpty())
            rows.last().detail += QStringLiteral(" · ") + f.diskName;
        if (!f.available)
            rows.last().summary = QStringLiteral("On %1, which isn't connected").arg(f.diskName);
        else if (!f.updatable)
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
        const auto [name, icon] = fileApp(pkg);
        r.name = name.isEmpty() ? desktopName(debDesktopFile(pkg)) : name;
        if (r.name.isEmpty())
            r.name = pkg;
        r.icon = icon.isEmpty() ? launcherIcon(pkg) : icon;
        r.kind = QStringLiteral("deb");
        r.kinds = {r.kind};
        r.version = m_installedDebs.value(pkg);
        r.installed = true;
        r.detail = QStringLiteral(".deb · installed from a file");
        r.removable = !m_protected.contains(pkg);
        r.summary = m_fileDebs.value(pkg).isEmpty() ? websiteUpdates() : QStringLiteral("Installed from a file");
        const auto job = m_jobs.value(pkg);
        r.status = job.first;
        r.percent = job.second;
        rows << r;
    }
    // apps RoninOS preinstalls, named and drawn from their launcher
    for (const QString &pkg : std::as_const(m_preinstalled)) {
        if (appDebs.contains(pkg) || m_fileDebs.contains(pkg) || !m_installedDebs.contains(pkg))
            continue;
        const DesktopEntry launcher = readDesktopEntry(debDesktopFile(pkg));
        AppListModel::Row r;
        r.appId = pkg;
        r.name = launcher.name.isEmpty() ? pkg : launcher.name;
        r.icon = launcherIcon(pkg);
        r.kind = QStringLiteral("deb");
        r.kinds = {r.kind};
        r.version = m_installedDebs.value(pkg);
        r.installed = true;
        r.detail = QStringLiteral(".deb · preinstalled");
        r.summary = QStringLiteral("Came with RoninOS");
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
    const AppPackage *deb = e->package(AppPackage::Deb);
    const bool fromVendor = deb && !deb->vendor.isEmpty();
    for (const auto &p : e->packages) {
        const bool fp = p.kind == AppPackage::Flatpak;
        const bool vendor = !p.vendor.isEmpty();   // its maker's own .deb: said plainly, never as RoninOS's
        packages << QVariantMap{
            {QStringLiteral("kind"), kindName(p.kind)},
            {QStringLiteral("label"), fp ? QStringLiteral("Flatpak")
                                              : vendor ? QStringLiteral("%1's package (.deb)").arg(p.vendor)
                                                       : QStringLiteral("RoninOS package (.deb)")},
            {QStringLiteral("detail"), fp ? QStringLiteral("Newest version · can't affect the rest of your system")
                                          : vendor ? QStringLiteral("From %1, not RoninOS · updates with the system").arg(p.vendor)
                                                   : QStringLiteral("Part of the system · updates with RoninOS")},
            {QStringLiteral("version"), vendor && p.installed ? m_installedDebs.value(p.ref) : p.version},
            {QStringLiteral("installed"), p.installed},
            {QStringLiteral("recommended"), (vendor && p.notice.isEmpty()) || (fp && !fromVendor)},
            {QStringLiteral("notice"), p.notice},
            {QStringLiteral("download"), fp ? qint64(0) : m_debSizes.value(p.ref).download},   // a Flatpak's: details()
            {QStringLiteral("disk"), fp ? qint64(0) : m_debSizes.value(p.ref).disk},
            {QStringLiteral("verified"), fp ? e->verified : vendor},
            {QStringLiteral("publisher"), fp ? (!e->verified ? QStringLiteral("Its maker hasn't confirmed this package. It may be made by the community.")
                                                : e->makerSite.isEmpty() ? QStringLiteral("Published by its maker")
                                                                         : QStringLiteral("Published by its maker, %1").arg(e->makerSite))
                                          : vendor ? QStringLiteral("Published by its maker, %1").arg(p.vendor) : QStringLiteral("Packaged for RoninOS")},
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
        {QStringLiteral("license"), readableLicence(e->license)},
        {QStringLiteral("news"), e->news},
        {QStringLiteral("newsVersion"), e->newsVersion},
        {QStringLiteral("newsDate"), e->newsDate > 0 ? QLocale(QLocale::English).toString(QDateTime::fromSecsSinceEpoch(e->newsDate).date(), QStringLiteral("d MMMM yyyy")) : QString()},
        {QStringLiteral("abandoned"), installedKind == QLatin1String("flatpak") ? endOfLifeOf(e->id) : QVariantMap{}},
        {QStringLiteral("cancellable"), canCancel(e->id)},
        {QStringLiteral("cancelling"), m_cancelled && m_running == e->id},
        {QStringLiteral("icon"), iconOf(*e)},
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
    if (!jobStatus(id).isEmpty())   // a second click before the button goes
        return;
    const AppEntry *e = m_catalog.find(id);
    if (!e || !e->package(kindFrom(kind)))
        return;
    const AppPackage p = *e->package(kindFrom(kind));
    const QString name = e->name;
    Pending job{id, [this, p, name]() -> Job * {
                    if (p.kind != AppPackage::Flatpak)
                        return m_debs->install(p.ref, name);
                    // never quietly on another disk than the one chosen
                    const AppsTarget to = m_flatpak->appsTarget();
                    if (!to.ready) {
                        auto *refused = new Job;
                        refused->finish(false, QStringLiteral("New apps install on %1, which isn't connected. Connect it, or choose another disk in Settings.").arg(to.name));
                        return refused;
                    }
                    return m_flatpak->install(p.ref, p.remote, name, to.disk);
                },
                [this, p, name](bool ok) {
                    refreshInstalled();
                    if (ok && p.kind == AppPackage::Deb)
                        restartIfRequired(name);
                }};
    job.doneTitle = QStringLiteral("%1 is installed").arg(name);
    job.failTitle = QStringLiteral("Couldn't install %1").arg(name);
    job.page = QStringLiteral("app");
    job.app = id;
    job.cancellable = true;
    job.flatpak = p.kind == AppPackage::Flatpak;
    enqueue(job);
}

QString Hub::debPackage(const QString &id) const
{
    const AppEntry *e = m_catalog.find(id);
    const AppPackage *d = e ? e->package(AppPackage::Deb) : nullptr;
    return d ? d->ref : id;   // a .deb installed from a file is its package name
}

bool Hub::removable(const QString &id, const QString &kind) const
{
    return kind != QLatin1String("deb") || !m_protected.contains(debPackage(id));
}

namespace {
// What a Flatpak app keeps for the person: ~/.var/app/<id>.
QString appDataFolder(const QString &id)
{
    static const QRegularExpression okId(QStringLiteral("\\A[A-Za-z0-9_-]+(\\.[A-Za-z0-9_-]+)+\\z"));
    return okId.match(id).hasMatch() ? QDir::homePath() + QStringLiteral("/.var/app/") + id : QString();
}

// Qt makes the trash itself, but not the folder it goes in, which a new home may not have yet.
bool toTrash(const QString &path)
{
    QDir().mkpath(QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation));
    return QFile::moveToTrash(path);
}
} // namespace

void Hub::remove(const QString &id, const QString &kind, bool deleteData)
{
    const QString dataOf = deleteData && kind == QLatin1String("flatpak") ? id : QString();
    // Part of RoninOS: never removed from here (the helper refuses it too)
    if (!removable(id, kind))
        return;
    if (const InstalledFlatpak *away = kind == QLatin1String("flatpak") ? onMissingDisk(id) : nullptr) {
        setMessage(QStringLiteral("This app is on %1, which isn't connected. Connect it to remove the app.").arg(away->diskName));
        return;
    }
    // An open app would keep running from deleted files: close it first (the question said so).
    if (kind == QLatin1String("flatpak") && flatpakRunning(id))
        m_commands->run(QStringLiteral("flatpak"), {QStringLiteral("kill"), id});
    if (kind == QLatin1String("appimage")) {
        if (m_files)
            enqueue({id, [this, id]() -> Job * { return m_files->removeAppImage(id); }, [this](bool) { refreshInstalled(); }});
        return;
    }
    if (kind == QLatin1String("deb") && (m_fileDebs.contains(id) || m_preinstalled.contains(id)) && !m_catalog.debAppPackages().contains(id)) {
        if (!m_installedDebs.contains(id))
            return;
        enqueue({id, [this, id]() -> Job * { return m_debs->remove(id, id); }, [this](bool) { refreshInstalled(); }});
        return;
    }
    const AppEntry *e = m_catalog.find(id);
    if ((!e || !e->package(kindFrom(kind))) && kind == QLatin1String("flatpak")) {
        // Installed, but not in the catalogue (gone from its remote, or no catalogue yet): remove by its ref.
        for (const auto &f : m_installedFlatpaks)
            if (f.id == id) {
                const QString ref = f.ref;
                enqueue({id, [this, ref, name = installedLook(id).first]() -> Job * { return m_flatpak->remove(ref, name); }, [this, dataOf](bool ok) { afterFlatpakRemoval(ok, dataOf); }});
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
             [this, dataOf, flatpak = p.kind == AppPackage::Flatpak](bool ok) {
                 if (flatpak)
                     afterFlatpakRemoval(ok, dataOf);
                 else
                     refreshInstalled();
             }});
}

// Runtimes only the removed app used are gigabytes: they go too, as `flatpak uninstall --unused`.
void Hub::afterFlatpakRemoval(bool ok, const QString &dataOf)
{
    refreshInstalled();
    // only once the app is gone, and never while another copy of it uses the same folder
    if (const QString folder = appDataFolder(dataOf); ok && !dataOf.isEmpty() && QFileInfo::exists(folder)
        && std::none_of(m_installedFlatpaks.cbegin(), m_installedFlatpaks.cend(), [&](const InstalledFlatpak &f) { return f.id == dataOf; })
        && !toTrash(folder))
        setMessage(QStringLiteral("The app is gone, but its settings and files couldn't be moved to the trash. They are in %1.").arg(folder));
    if (ok)
        enqueue({QStringLiteral("flatpak-unused"), [this] { return m_flatpak->removeUnused(); }, [this](bool) { refreshInstalled(); }});
}

QVariantMap Hub::removeInfo(const QString &id, const QString &kind) const
{
    QString keeps;
    if (kind == QLatin1String("flatpak"))
        keeps = QStringLiteral("Its settings and files stay in your home folder, so they come back if you install it again.");
    else if (kind == QLatin1String("appimage"))
        keeps = QStringLiteral("The AppImage file in your Applications folder is deleted. Its settings in your home folder stay.");
    else {
        keeps = QStringLiteral("Its settings in your home folder stay.");
        const QStringList sources = m_debs ? m_debs->installedFromFiles().value(id) : QStringList{};
        const QStringList gone = sourcesGoneWith(id);   // RemoveDeb takes these too
        if (std::any_of(sources.begin(), sources.end(), [&](const QString &s) { return !gone.contains(s); }))
            keeps += QStringLiteral(" The app source it added stays. You can remove it in Library, under App sources.");
    }
    // Firefox comes as RoninOS's web browser: without it, links open nowhere until another one is in
    QString warning;
    if (kind == QLatin1String("deb") && id == QLatin1String("firefox") && m_preinstalled.contains(id) && firefoxIsDefaultBrowser())
        warning = QStringLiteral("Firefox is your default web browser. Install another browser first, or links won't open.");
    return {{QStringLiteral("keeps"), keeps}, {QStringLiteral("warning"), warning},
            {QStringLiteral("data"), kind == QLatin1String("flatpak") && QFileInfo::exists(appDataFolder(id))},
            {QStringLiteral("open"), kind == QLatin1String("flatpak") && flatpakRunning(id)}};
}

// The web browser links open in: gio's first line ends in its launcher's name, in whatever language gio
// speaks. Not known: taken to be Firefox, so the warning is never left out (review 20 Dec: it was said
// to someone whose default was Chrome).
bool Hub::firefoxIsDefaultBrowser() const
{
    QString out;
    if (!m_commands || m_commands->run(QStringLiteral("gio"), {QStringLiteral("mime"), QStringLiteral("x-scheme-handler/https")}, &out) != 0)
        return true;
    const QString first = out.section(QLatin1Char('\n'), 0, 0).trimmed();
    if (!first.endsWith(QLatin1String(".desktop")))
        return true;
    return first.section(QLatin1Char(' '), -1).startsWith(QLatin1String("firefox"));
}

// `flatpak ps` lists the apps running right now.
bool Hub::flatpakRunning(const QString &id) const
{
    QString out;
    if (!m_commands || m_commands->run(QStringLiteral("flatpak"), {QStringLiteral("ps"), QStringLiteral("--columns=application")}, &out) != 0)
        return false;
    for (const QString &line : out.split(QLatin1Char('\n')))
        if (line.trimmed() == id)
            return true;
    return false;
}

// The app, when it is installed on a disk that isn't connected.
const InstalledFlatpak *Hub::onMissingDisk(const QString &id) const
{
    for (const auto &f : m_installedFlatpaks)
        if (f.id == id && !f.available)
            return &f;
    return nullptr;
}

bool Hub::open(const QString &id, const QString &kind)
{
    bool started = false;
    if (const InstalledFlatpak *away = kind == QLatin1String("flatpak") ? onMissingDisk(id) : nullptr) {
        setMessage(QStringLiteral("This app is on %1, which isn't connected. Connect it to open the app.").arg(away->diskName));
        return false;
    }
    if (kind == QLatin1String("flatpak")) {  // works for installed apps the catalogue doesn't know too
        // as the menu and the dock open it: in RoninOS's colours, and in a group of its own
        const QString runApp = QStringLiteral("/usr/lib/roninos/run-app");
        started = QFile::exists(runApp) ? QProcess::startDetached(runApp, {QStringLiteral("flatpak"), QStringLiteral("run"), id})
                                        : QProcess::startDetached(QStringLiteral("flatpak"), {QStringLiteral("run"), id});
    } else if (kind == QLatin1String("appimage")) {
        for (const auto &a : m_appImages)
            if (a.id == id)
                started = QProcess::startDetached(a.path, {});
    } else {
        const AppEntry *e = m_catalog.find(id);
        const AppPackage *deb = e ? e->package(AppPackage::Deb) : nullptr;
        // the maker's own .deb brings its own launcher, not named like Flathub's app
        if (deb && !deb->vendor.isEmpty())
            started = launchDesktopFile(debDesktopFile(deb->ref), id);
        else
            started = e ? launchDesktopFile(QStandardPaths::locate(QStandardPaths::ApplicationsLocation,
                                                               e->desktopId.isEmpty() ? e->id + QStringLiteral(".desktop") : e->desktopId), id)
                    : launchDesktopFile(debDesktopFile(id), id);  // a .deb installed from a file
    }
    if (started)
        setOpening(id);
    return started;
}

// Open showed nothing while an app started (owner 19 Dec): "Opening" until its window takes the
// focus from RoninHub, or for 10 s for an app that shows none.
void Hub::setOpening(const QString &id)
{
    if (m_opening != id) {
        m_opening = id;
        emit openingChanged();
    }
    if (id.isEmpty())
        return;
    const int serial = ++m_openingSerial;
    QTimer::singleShot(10000, this, [this, serial] {
        if (serial == m_openingSerial)
            setOpening({});
    });
}

void Hub::setWindowActive(bool active)
{
    m_windowActive = active;
    if (!active)
        setOpening({});
}

// GLib's launcher reads the entry as the desktop entry rules say (field codes, quoting, Terminal=true,
// D-Bus activation): QSettings took an Exec line with quotes or commas apart (audit 19 Dec). gio
// returns once the app is started; RoninHub does not wait for it (review 20 Dec: a slow app froze the
// window for up to 5 s). An answer that comes at once counts here; a failure later ends "Opening".
bool Hub::launchDesktopFile(const QString &file, const QString &id)
{
    if (file.isEmpty() || !m_commands)
        return false;
    auto code = std::make_shared<int>(-2);   // -2: no answer yet; -3: answered later
    QPointer<Hub> self(this);
    m_commands->start(QStringLiteral("gio"), {QStringLiteral("launch"), file}, [self, id, code](int c) {
        if (*code != -3) {
            *code = c;
            return;
        }
        if (c != 0 && self && self->m_opening == id)
            self->setOpening({});
    });
    if (*code != -2)
        return *code == 0;
    *code = -3;
    return true;
}

void Hub::checkUpdates()
{
    m_unchecked.clear();  // every row starts chosen after a check
    m_updatesState = QStringLiteral("checking");
    emit updatesChanged();
    enqueue({checkKey, [this] { return m_debs->refresh(); }, [this](bool ok) {
        // turned away, not failed (independent audit of main 2026-12-16): busy (an app or the driver
        // installing, another user's check) is no check at all, the bar keeps the last one's word;
        // someone who isn't an administrator may not refresh, so their check is the system's lists
        // as the last refresh left them, dated then
        const bool busy = !ok && m_doneRefusal == QLatin1String("Busy");
        const qint64 fetched = !ok && m_doneRefusal == QLatin1String("NotAllowed") ? m_debs->listsFetchedAt() : 0;
        m_checkTurnedAway = busy;   // the timer's service tries again soon (review of #52)
        // busy changes nothing, the page's error included (review of lab/roninhub-audit8)
        // nor a good check whose list is still being read (review of #52)
        if (!busy) {
            m_refreshNotAllowed = !ok && m_doneRefusal == QLatin1String("NotAllowed");
            m_refreshFailed = !ok && !m_refreshNotAllowed;
            // apt couldn't fetch for want of a network (the helper says so): offline, whatever
            // NetworkManager says (second audit of main 2026-12-16)
            m_refreshNoNetwork = m_refreshFailed && m_doneMessage == kRefreshNoNetwork;
            m_refreshNoRoom = m_refreshFailed && m_doneMessage == kRefreshNoRoom;
            m_checkPending = !(m_refreshNotAllowed && fetched <= 0);
            m_pendingFetchedAt = fetched;
        }
        m_updatesState.clear();
        refreshUpdateList();
    }});
}

// Asking the helper and the Flatpak remotes can take seconds (or a network timeout); never on the UI thread.
void Hub::refreshUpdateList()
{
    timingMark(QStringLiteral("updates: list starts"));
    if (!m_listKnown && !m_firstListPending) {
        m_firstListPending = true;
        emit updatesChanged();
    }
    if (m_listReading) {
        m_refreshAgain = true;
        return;
    }
    if (!m_updatesWatcher) {
        m_updatesWatcher = new QFutureWatcher<UpdateLists>(this);
        connect(m_updatesWatcher, &QFutureWatcher<UpdateLists>::finished, this, [this] {
            m_listReading = false;
            m_listKnown = true;
            m_firstListPending = false;  // before applyUpdates says the list changed
            applyUpdates(m_updatesWatcher->result());
            timingMark(QStringLiteral("updates: list in"));
            // a list that couldn't be read is no check: the bar must not show it as up to date
            // nor is one whose refresh failed (no internet): the list is the old one
            // nor one read with no refresh at all (RoninHub opening): the bar keeps the last check's word
            const bool unreadable = !m_updatesWatcher->result().systemError.isEmpty();
            m_listFailed = unreadable || (m_runIsCheck && m_refreshFailed);
            // a refresh that failed with no internet: not a real failure, the bar waits for the next
            // try (audit of main 2026-12-16); asked now, as the refresh just ended
            m_listOffline = m_listFailed && !unreadable && (m_refreshNoNetwork || !online());
            m_listChecked = m_runIsCheck || unreadable;
            if (m_runIsCheck && !m_listFailed)
                m_checkedAt = m_runFetchedAt > 0 ? m_runFetchedAt : QDateTime::currentSecsSinceEpoch();
            // with the firmware still to come, the bar would lose it for a moment; another list read before that
            // is no check, so this one's word is written now
            if (!m_firmwareReading || m_refreshAgain)
                writeStatus();
            if (std::exchange(m_refreshAgain, false))
                refreshUpdateList();
            else
                updatesRead();
        });
    }
    m_foundElsewhere = false;
    m_runIsCheck = std::exchange(m_checkPending, false);
    m_runFetchedAt = m_runIsCheck ? std::exchange(m_pendingFetchedAt, 0) : 0;
    IFlatpak *fp = m_flatpak;
    IDebs *debs = m_debs;
    IFiles *files = m_files;
    // fwupd looks at the hardware, which takes seconds: at a check and the first time, not after every install
    if (m_firmware && (m_runIsCheck || !m_firmwareKnown))
        readFirmware(m_runIsCheck);
    m_listReading = true;
    m_updatesWatcher->setFuture(QtConcurrent::run([fp, debs, files] {
        UpdateLists lists;
        lists.system = debs->upgrades(&lists.systemError);
        lists.apps = fp->updates();
        lists.appImages = files ? files->appImageUpdates() : QStringList{};
        lists.skipped = debs->skippedSources();
        lists.endOfLife = fp->endOfLife();
        return lists;
    }));
}

// Beside the lists, which don't wait for it: it can take 40 seconds (review 25 Dec). Its rows come when it is read.
void Hub::readFirmware(bool refresh)
{
    m_firmwareKnown = true;
    if (m_firmwareReading) {
        m_firmwareAgain = true;
        m_firmwareRefresh = m_firmwareRefresh || refresh;
        return;
    }
    if (!m_firmwareWatcher) {
        m_firmwareWatcher = new QFutureWatcher<FirmwareRead>(this);
        connect(m_firmwareWatcher, &QFutureWatcher<FirmwareRead>::finished, this, [this] {
            m_firmwareReading = false;
            if (std::exchange(m_firmwareAgain, false)) {   // what it read may be old by now
                readFirmware(std::exchange(m_firmwareRefresh, false));
                return;
            }
            const FirmwareRead read = m_firmwareWatcher->result();
            if (read.ok) {
                m_firmwareUpdates = read.updates;
                rebuildUpdateRows();
            }
            if (!m_listReading)
                writeStatus();   // while the lists are being read, their end writes it
            updatesRead();
        });
    }
    m_firmwareReading = true;
    m_firmwareWatcher->setFuture(QtConcurrent::run([firmware = m_firmware, refresh] {
        FirmwareRead read;
        read.updates = firmware->updates(refresh, &read.ok);
        return read;
    }));
}

// Once both the lists and the firmware are in.
void Hub::updatesRead()
{
    if (m_listReading || m_firmwareReading)
        return;
    emit updatesRefreshed();
    if (std::exchange(m_backgroundCheck, false)) {
        announceMoreUpdates();
        emit checked();
    }
}

void Hub::applyUpdates(const UpdateLists &lists)
{
    m_updatesError = m_refreshNoRoom ? kRefreshNoRoom
                   : m_refreshFailed ? QStringLiteral("Couldn't check for updates. Check your internet connection.")
                   : m_refreshNotAllowed && lists.systemError.isEmpty() ? QStringLiteral("Only an administrator can check for updates.")
                   : !lists.systemError.isEmpty() ? QStringLiteral("Couldn't check RoninOS for updates. Try again later.")
                   : QString();
    // a list that could not be read is not an empty one: what was known stays
    if (lists.systemError.isEmpty())
    {
        m_upgrades.clear();
        m_newWithThem.clear();
        for (const auto &u : lists.system)
            (u.from.isEmpty() ? m_newWithThem : m_upgrades) << u;
    }
    m_systemUpgrades = int(m_upgrades.size());
    m_systemStaged = m_debs->staged();
    m_appImageUpdates = lists.appImages;
    m_appUpdates = lists.apps;
    if (m_endOfLife != lists.endOfLife) {
        m_endOfLife = lists.endOfLife;
        emit installedChanged();   // abandoned()
        bump();
    }
    m_skipped.clear();
    for (const auto &s : lists.skipped)
        m_skipped << skippedSentence(sourceName(s.file), s);
    // else this list was read before the last of them ended, and the next one drops them: the run asks for it when it ends
    if (!m_refreshAgain && m_updatesState != QLatin1String("updating"))
        m_updatedApps.clear();
    rebuildUpdateRows();
}

void Hub::markUpdated(const QString &id)
{
    m_updatedApps.insert(id);
    m_updates->setJob(id, QStringLiteral("updated"), 100);  // until the next list drops the row
}

// One row per update: Applications (Flatpak, AppImage) right away, System Software (each apt
// package; apps from their own apt source by their name) at the next restart.
void Hub::rebuildUpdateRows()
{
    m_staged = m_debs->stagedPackages();
    const auto finishRow = [this](AppListModel::Row &r) {
        r.key = r.kind + QLatin1Char(':') + r.appId;
        if (r.group == QLatin1String("system")) {
            const bool inJob = m_systemJobRows.contains(r.key);
            r.jobKey = inJob ? QStringLiteral("system") : QStringLiteral("-");  // "-": no job is shown on it
            r.status = inJob ? m_jobs.value(QStringLiteral("system")).first : QString();
            r.percent = inJob ? m_jobs.value(QStringLiteral("system")).second : 0;
            if (r.status.isEmpty() && m_staged.contains(r.appId))
                r.status = QStringLiteral("staged");
        } else {
            r.status = m_jobs.value(r.appId).first;
            r.percent = m_jobs.value(r.appId).second;
            if (r.status.isEmpty() && r.group == QLatin1String("apps") && m_updatedApps.contains(r.appId)) {
                r.status = QStringLiteral("updated");
                r.percent = 100;
            }
        }
        r.selected = r.group != QLatin1String("firmware") && r.status.isEmpty() && !m_unchecked.contains(r.key) && !m_runKeys.contains(r.key);
    };
    QList<AppListModel::Row> rows;
    for (const auto &u : m_upgrades) {
        AppListModel::Row r;
        r.appId = u.name;
        r.size = u.size;
        r.group = QStringLiteral("system");
        if (m_fileDebs.value(u.name).isEmpty()) {
            r.name = u.name;
            r.kind = QStringLiteral("system");
            r.detail = u.from + QStringLiteral(" → ") + u.to;
        } else {
            // an app installed from a downloaded .deb that updates from its own apt source
            r.name = desktopName(debDesktopFile(u.name));
            if (r.name.isEmpty())
                r.name = u.name;
            r.kind = QStringLiteral("deb");
            r.version = u.to;
            r.detail = QStringLiteral("From its own source · installs at restart");
        }
        finishRow(r);
        rows << r;
    }
    for (const QString &id : m_appImageUpdates) {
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
        finishRow(r);
        rows << r;
    }
    for (const auto &u : m_appUpdates) {
        const AppEntry *e = m_catalog.find(u.id);
        AppListModel::Row r = e ? rowFor(*e) : AppListModel::Row{};
        if (!e) {
            const auto [name, icon] = installedLook(u.id);
            r.appId = u.id;
            r.name = name;
            r.icon = icon;
        }
        r.kind = QStringLiteral("flatpak");
        r.detail = QStringLiteral("App update · Flatpak");
        r.group = QStringLiteral("apps");
        r.asks = u.asks;
        if (e)
            r.news = e->news;
        finishRow(r);
        rows << r;
    }
    for (const auto &u : std::as_const(m_firmwareUpdates)) {
        AppListModel::Row r;
        r.appId = u.device;
        r.name = u.name;
        r.kind = QStringLiteral("firmware");
        r.group = QStringLiteral("firmware");
        r.detail = u.from.isEmpty() ? u.to : u.from + QStringLiteral(" → ") + u.to;
        r.size = u.size;
        r.news = u.news;
        finishRow(r);
        rows << r;
    }
    m_updates->setRows(rows);
    emit updatesChanged();
}

int Hub::selectedUpdateCount() const
{
    return int(std::count_if(m_updates->rows().cbegin(), m_updates->rows().cend(), [](const AppListModel::Row &r) { return r.selected; }));
}

void Hub::setUpdateSelected(const QString &key, bool selected)
{
    for (const auto &r : m_updates->rows())
        if (r.key == key && r.status.isEmpty() && r.group != QLatin1String("firmware")) {   // a row being updated or staged stays as it is
            if (selected)
                m_unchecked.remove(key);
            else
                m_unchecked.insert(key);
            m_updates->setSelected(key, selected);
            emit updatesChanged();
            return;
        }
}

void Hub::selectAllUpdates()
{
    m_unchecked.clear();
    for (const auto &r : m_updates->rows())
        if (r.status.isEmpty() && r.group != QLatin1String("firmware"))
            m_updates->setSelected(r.key, true);
    emit updatesChanged();
}

void Hub::selectNoUpdates()
{
    for (const auto &r : m_updates->rows())
        if (r.status.isEmpty()) {
            m_unchecked.insert(r.key);
            m_updates->setSelected(r.key, false);
        }
    emit updatesChanged();
}

Hub::Choice Hub::currentChoice() const
{
    Choice c;
    c.everyApp = true;
    QSet<QString> chosen;
    for (const auto &r : m_updates->rows()) {
        if (r.kind == QLatin1String("flatpak") && !r.selected && r.status.isEmpty())
            c.everyApp = false;
        if (r.selected)
            chosen.insert(r.key);
    }
    for (const auto &u : m_appUpdates)
        if (chosen.contains(QStringLiteral("flatpak:") + u.id))
            c.apps << u;
    for (const QString &id : m_appImageUpdates)
        if (chosen.contains(QStringLiteral("appimage:") + id))
            c.appImages << id;
    // The system packages chosen now, with those already staged (the restart installs them together).
    // Read now: right after a download the rows may not show it yet, and a staged package must
    // never drop out of the batch.
    const QStringList staged = m_debs->stagedPackages();
    bool anyNew = false;
    for (const auto &u : m_upgrades) {
        const QString kind = m_fileDebs.value(u.name).isEmpty() ? QStringLiteral("system") : QStringLiteral("deb");
        if (chosen.contains(kind + QLatin1Char(':') + u.name)) {
            anyNew = true;
            c.system << u.name;
        } else if (staged.contains(u.name)) {
            c.system << u.name;
        }
    }
    if (!anyNew)
        c.system.clear();
    c.wholeBatch = !c.system.isEmpty() && c.system.size() == m_upgrades.size();
    return c;
}

void Hub::updateAll()
{
    selectAllUpdates();
    // even with no rows: the sweep updates runtimes no app row shows
    runChoice(currentChoice());
}

void Hub::updateSelected()
{
    if (m_updatesState == QLatin1String("updating") || m_updatesState == QLatin1String("checking") || selectedUpdateCount() == 0)
        return;
    const Choice c = currentChoice();
    if (c.system.isEmpty() || c.wholeBatch)
        runChoice(c);
    else
        planThenRun(c);
}

// A part of the system packages: apt says first what they need, off the UI thread.
void Hub::planThenRun(const Choice &choice)
{
    m_updatesState = QStringLiteral("updating");
    m_selectionProblem.clear();
    emit updatesChanged();
    if (!m_planWatcher) {
        m_planWatcher = new QFutureWatcher<PlanResult>(this);
        connect(m_planWatcher, &QFutureWatcher<PlanResult>::finished, this, [this] {
            const PlanResult result = m_planWatcher->result();
            Choice c = m_pendingChoice;
            if (!result.error.isEmpty()) {
                m_selectionProblem = result.error;
                m_updatesState.clear();
                emit updatesChanged();
                return;
            }
            // updates left out that the choice needs a newer version of; packages new to the system
            // come with it, as they do with the whole batch
            QStringList extra;
            for (const auto &p : result.plan)
                if (!c.system.contains(p.name) && std::any_of(m_upgrades.cbegin(), m_upgrades.cend(), [&](const UpgradeInfo &u) { return u.name == p.name; }))
                    extra << p.name;
            if (extra.isEmpty()) {
                runChoice(c);
                return;
            }
            m_dependencyPrompt.clear();
            for (const QString &name : extra) {
                QString shown = name;
                for (const auto &r : m_updates->rows())
                    if (r.group == QLatin1String("system") && r.appId == name)
                        shown = r.name;
                m_dependencyPrompt << shown;
            }
            m_pendingChoice.system += extra;
            m_pendingExtra = extra;
            emit updatesChanged();
        });
    }
    m_pendingChoice = choice;
    IDebs *debs = m_debs;
    const QStringList names = choice.system;
    m_planWatcher->setFuture(QtConcurrent::run([debs, names] {
        PlanResult r;
        r.plan = debs->planUpgrades(names, &r.error);
        return r;
    }));
}

void Hub::answerDependencies(bool yes)
{
    if (m_dependencyPrompt.isEmpty())
        return;
    m_dependencyPrompt.clear();
    const QStringList extra = std::exchange(m_pendingExtra, {});
    if (!yes) {
        m_updatesState.clear();
        emit updatesChanged();
        return;
    }
    for (const auto &r : m_updates->rows())
        if (r.group == QLatin1String("system") && extra.contains(r.appId)) {
            m_unchecked.remove(r.key);
            m_updates->setSelected(r.key, true);
        }
    Choice c = m_pendingChoice;
    QStringList ordered;   // in the list's order
    for (const auto &u : m_upgrades)
        if (c.system.contains(u.name))
            ordered << u.name;
    c.system = ordered;
    c.wholeBatch = c.system.size() == m_upgrades.size();
    runChoice(c);
}

void Hub::dismissSelectionProblem()
{
    m_selectionProblem.clear();
    emit updatesChanged();
}

QVariantMap Hub::firmware(const QString &device) const
{
    for (const auto &u : m_firmwareUpdates)
        if (u.device == device)
            return {{QStringLiteral("name"), u.name}, {QStringLiteral("from"), u.from}, {QStringLiteral("to"), u.to},
                    {QStringLiteral("restart"), u.restart}, {QStringLiteral("encryption"), u.encryption}};
    return {};
}

void Hub::installFirmware(const QString &device)
{
    const auto at = std::find_if(m_firmwareUpdates.cbegin(), m_firmwareUpdates.cend(), [&](const FirmwareUpdate &u) { return u.device == device; });
    if (!m_firmware || at == m_firmwareUpdates.cend() || !jobStatus(device).isEmpty())
        return;
    Pending job{device, [this, u = *at] { return m_firmware->install(u); }, [this, u = *at](bool ok) {
        if (!ok)
            return;
        m_firmwareUpdates.removeIf([&u](const FirmwareUpdate &f) { return f.device == u.device; });
        m_firmwareAgain = m_firmwareAgain || m_firmwareReading;   // what is being read may still have it
        rebuildUpdateRows();
        writeStatus();
        if (m_firmware->restartNeeded())
            needRestart(QStringLiteral("Restart your PC to finish updating %1").arg(u.name));
        else
            announce(QStringLiteral("%1 is updated").arg(u.name), QString(), QStringLiteral("updates"));
    }};
    job.failTitle = QStringLiteral("Couldn't update %1").arg(at->name);
    job.page = QStringLiteral("updates");
    enqueue(job);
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
    if (updateRowsIn(QStringLiteral("system")) > 0)
        for (const auto &u : m_newWithThem)
            total += u.size;
    return total;
}

// The packages new to the system that come with its updates, in a sentence; none, no sentence.
QString Hub::updatesBring() const
{
    if (m_newWithThem.isEmpty())
        return QString();
    QStringList names;
    for (const auto &u : m_newWithThem.mid(0, 3))
        names << u.name;
    const qsizetype more = m_newWithThem.size() - names.size();
    return QStringLiteral("These also bring what they need or recommend: %1%2.").arg(names.join(QStringLiteral(", ")), more > 0 ? QStringLiteral(" and %1 more").arg(more) : QString());
}

// Apps one by one (each row shows its own progress), the sweep when every app was chosen, AppImages,
// then the system packages for the next restart. A failed one doesn't stop the rest.
void Hub::runChoice(const Choice &choice)
{
    m_updatesState = QStringLiteral("updating");
    m_systemJobRows.clear();
    m_runKeys.clear();
    for (const auto &r : m_updates->rows()) {
        if (r.group == QLatin1String("system") && (choice.wholeBatch ? r.status != QLatin1String("staged") : choice.system.contains(r.appId)))
            m_systemJobRows.insert(r.key);
        if (r.selected)
            m_runKeys.insert(r.key);
    }
    rebuildUpdateRows();
    const bool system = !choice.system.isEmpty();
    const bool apps = !choice.apps.isEmpty() || choice.everyApp || !choice.appImages.isEmpty();
    auto left = std::make_shared<int>(0);
    auto appsOk = std::make_shared<bool>(true);
    auto oneDone = [this, left, appsOk, system, apps] {
        if (--*left > 0)
            return;
        m_updatesState = QStringLiteral("done");
        m_systemJobRows.clear();
        m_runKeys.clear();
        // taken back: the page says so now, as the list isn't read again until the helper is free
        if (m_doneCancelled)
            rebuildUpdateRows();
        refreshUpdateList();
        if (apps)
            bringAddonsBack();
        // a system batch says so with its own restart notice
        if (!system && apps)
            announce(*appsOk ? QStringLiteral("Your apps are updated") : QStringLiteral("Couldn't update all your apps"),
                     *appsOk ? QString() : m_message, QStringLiteral("updates"));
    };
    QList<Pending> jobs;
    for (const auto &f : choice.apps)
        jobs << Pending{f.id, [this, f] { return m_flatpak->update(f.ref, f.user, f.disk); }, [this, appsOk, oneDone, id = f.id](bool ok) {
            *appsOk = *appsOk && ok;
            if (ok)
                markUpdated(id);
            refreshInstalled();
            oneDone();
        }};
    if (choice.everyApp)
        jobs << Pending{updatesKey, [this] { return m_flatpak->updateAll(); }, [this, appsOk, oneDone](bool ok) {
            *appsOk = *appsOk && ok;
            refreshInstalled();
            oneDone();
        }};
    if (m_files)
        for (const QString &id : choice.appImages)
            jobs << Pending{id, [this, id]() -> Job * { return m_files->updateAppImage(id); }, [this, appsOk, oneDone, id](bool ok) {
                *appsOk = *appsOk && ok;
                if (ok)
                    markUpdated(id);
                refreshInstalled();
                oneDone();
            }};
    if (system) {
        const QStringList packages = choice.wholeBatch ? QStringList{} : choice.system;
        jobs << Pending{QStringLiteral("system"), [this, packages] { return m_debs->downloadUpgrades(packages); }, [this, oneDone](bool ok) {
            if (ok && m_debs->staged()) {
                m_updates->setJob(QStringLiteral("system"), QStringLiteral("staged"), 0);
                needRestart(QStringLiteral("Restart your PC to finish updating RoninOS"));
            }
            oneDone();
        }};
    }
    *left = int(jobs.size());
    emit updatesChanged();
    if (jobs.isEmpty()) {
        *left = 1;
        oneDone();
        return;
    }
    for (const auto &p : jobs)
        enqueue(p);
}

QString Hub::jobStatus(const QString &id) const { return m_jobs.value(id).first; }
int Hub::jobPercent(const QString &id) const { return m_jobs.value(id).second; }

void Hub::setJob(const QString &key, const QString &status, int percent, const QString &phase)
{
    if (status.isEmpty())
        m_jobs.remove(key);
    else
        m_jobs.insert(key, {status, percent});
    for (auto *m : {m_discover, m_search, m_library, m_updates})
        m->setJob(key, status, percent);
    bump();
    if (key == fileKey(m_fileInfo.path))
        emit fileChanged();
    emit jobChanged(key, percent, phase, status);
}

void Hub::enqueue(const Pending &p)
{
    m_queue << p;
    emit busyChanged();
    setJob(p.key, QStringLiteral("waiting"), 0);
    if (m_running.isEmpty())
        runNext();
}

// Not an app's update: that one belongs to the Updates page's run.
bool Hub::canCancel(const QString &id) const
{
    if (m_running == id)
        return !m_cancelled && m_runningJob && m_runningJob->canCancel() && (m_runningCancellable || m_runningJob->isWaiting());
    return std::any_of(m_queue.cbegin(), m_queue.cend(), [&](const Pending &p) { return p.key == id && p.cancellable; });
}

QString Hub::waitingJob() const
{
    return m_runningJob && m_runningJob->isWaiting() && canCancel(m_running) ? m_running : QString();
}

void Hub::cancel(const QString &id)
{
    if (!canCancel(id))
        return;
    if (m_running == id) {
        m_cancelled = true;
        if (m_runningFlatpak)
            leaveSweep(QDateTime::currentMSecsSinceEpoch());
        bump();
        m_runningJob->cancel();   // it ends by itself: runNext() goes on then
        return;
    }
    const auto at = std::find_if(m_queue.cbegin(), m_queue.cend(), [&](const Pending &p) { return p.key == id && p.cancellable; });
    const Pending p = *at;
    m_queue.erase(at);
    setJob(id, QString(), 0);
    if (p.done)
        p.done(false);
    emit jobFinished(id, false, QString());
    emit busyChanged();
}

// A cancelled install leaves the runtimes that were already in, gigabytes at times. Flatpak's own service still
// finishes the piece it was putting in, and doesn't say when. So the sweep is written down, runs with no other job
// going, and runs again later: only one that starts long after the cancelling is the last.
void Hub::leaveSweep(qint64 since)
{
    m_sweepSince = since;
    if (!m_sweepFile.isEmpty()) {
        QDir().mkpath(QFileInfo(m_sweepFile).absolutePath());
        QSaveFile f(m_sweepFile);
        if (f.open(QIODevice::WriteOnly)) {
            f.write(QByteArray::number(since) + '\n');
            f.commit();
        }
    }
    waitToSweep(m_sweepMs);   // from here on: a slow disk must not use the wait up
}

void Hub::setSweepFile(const QString &file)
{
    m_sweepFile = file;
    QFile f(file);
    if (!f.open(QIODevice::ReadOnly))
        return;
    m_sweepSince = qBound(qint64(1), f.read(64).trimmed().toLongLong(), QDateTime::currentMSecsSinceEpoch());
    waitToSweep(m_sweepMs);   // RoninHub was closed before the last one
}

void Hub::waitToSweep(qint64 ms)
{
    if (!m_sweepTimer) {
        m_sweepTimer = new QTimer(this);
        m_sweepTimer->setSingleShot(true);
        connect(m_sweepTimer, &QTimer::timeout, this, &Hub::sweepIfDue);
    }
    m_sweepTimer->start(int(qMax(qint64(0), ms)));
}

void Hub::sweepIfDue()
{
    // while another job goes, its end calls this again
    if (!m_sweepSince || !m_sweepTimer || m_sweepTimer->isActive() || !m_running.isEmpty() || !m_queue.isEmpty())
        return;
    const qint64 since = m_sweepSince, started = QDateTime::currentMSecsSinceEpoch();
    waitToSweep(m_sweepAgainMs);
    Pending job{QStringLiteral("flatpak-unused"), [this] { return m_flatpak->removeUnused(); }, [this, since, started](bool ok) {
        refreshInstalled();
        if (!ok || since != m_sweepSince || started - since < m_sweepAgainMs)
            return;   // once more, later
        m_sweepSince = 0;
        m_sweepTimer->stop();
        QFile::remove(m_sweepFile);
    }};
    job.quiet = true;
    enqueue(job);
}

void Hub::runNext()
{
    if (!m_running.isEmpty())
        return;
    if (m_queue.isEmpty()) {
        emit busyChanged();
        emit idle();
        if (m_foundElsewhere)
            refreshUpdateList();
        return;
    }
    const Pending p = m_queue.takeFirst();
    m_running = p.key;
    setJob(p.key, QStringLiteral("running"), 0);
    Job *job = p.start();
    m_runningJob = job;
    m_runningCancellable = p.cancellable;
    m_runningPage = p.page;
    m_runningFlatpak = p.flatpak;
    m_cancelled = false;
    bump();   // whether it can be cancelled
    // A job that hangs (a stalled download) must not hold up every later one: with no progress for
    // m_stallMs it is cancelled and counted as failed, if it can be cancelled.
    auto ended = std::make_shared<bool>(false);
    auto *watchdog = new QTimer(this);
    watchdog->setSingleShot(true);
    watchdog->setInterval(m_stallMs);
    connect(job, &Job::progress, this, [this, key = p.key, job, watchdog, ended](int percent, const QString &phase) {
        if (*ended)
            return;
        watchdog->start();
        setJob(key, job->isWaiting() ? QStringLiteral("waiting") : QStringLiteral("running"), percent, phase);
    });
    auto end = [this, p, job, watchdog, ended](bool ok, const QString &why, bool stalled) {
        if (*ended)
            return;
        *ended = true;
        // the person stopped it: no failure to tell them of
        const bool cancelled = std::exchange(m_cancelled, false) && !ok;
        m_doneCancelled = cancelled;
        const QString message = cancelled || p.quiet ? QString() : why;
        m_runningJob.clear();
        watchdog->deleteLater();
        if (stalled && !job->isFinished())
            connect(job, &Job::finished, job, &QObject::deleteLater);  // its work may still report to it
        else
            job->deleteLater();
        m_running.clear();
        setJob(p.key, QString(), 0);
        m_doneMessage = message;  // for p.done: why it failed
        m_doneRefusal = job->isFinished() && !ok ? job->refusal() : QString();
        // one that ended well may have a word to say too. Someone who isn't an administrator hears nothing
        // of the package lists RoninHub refreshes by itself: for its check when it opens (the Updates page
        // says who can check) and for a first start without a catalogue (it shows what the system's lists have)
        const bool ownRefresh = p.key == checkKey || p.key == catalogKey;
        if (!message.isEmpty() && !(ownRefresh && m_doneRefusal == QLatin1String("NotAllowed")))
            setMessage(message);
        if (p.done)
            p.done(ok);
        if (const QString title = ok ? p.doneTitle : p.failTitle; !title.isEmpty() && !cancelled)
            announce(title, message, p.page, p.app);
        emit jobFinished(p.key, ok, message);
        runNext();
        sweepIfDue();
        if (m_running.isEmpty())
            updateDetails();   // what there is to download depends on the runtimes that are in
            readDebSize();     // of the one just removed
    };
    if (job->isFinished()) {
        end(job->ok(), job->message(), false);
        return;
    }
    connect(job, &Job::finished, this, [end](bool ok, const QString &message) { end(ok, message, false); });
    connect(job, &Job::canCancelChanged, this, [this, ended] {
        if (!*ended)
            bump();
    });
    connect(job, &Job::cancelRefused, this, [this, ended] {
        if (*ended)
            return;
        m_cancelled = false;   // it goes on, and says so if it fails
        bump();
    });
    connect(watchdog, &QTimer::timeout, this, [this, key = p.key, job, watchdog, end] {
        // System jobs run in the helper as root and can't be stopped from here: apt goes on, so
        // RoninHub waits for it rather than say it stopped it and start the next job beside it.
        // Nor is a download of its, which only a person cancels: it may have begun to install by then.
        if (job->isWaiting())   // it hasn't begun
            return watchdog->start();
        if (!job->stopsAtOnce()) {
            setJob(key, QStringLiteral("running"), job->percent(), QStringLiteral("Taking longer than usual"));
            return;
        }
        job->cancel();
        end(false, QStringLiteral("This stopped responding, so RoninHub stopped it. Try again."), true);
    });
    watchdog->start();
}

void Hub::bump()
{
    ++m_revision;
    emit revisionChanged();
}

qint64 Hub::freeSpace() const { return QStorageInfo(QStringLiteral("/")).bytesAvailable(); }

void Hub::setMachine(IMachine *machine)
{
    delete m_machine;
    m_machine = machine;
}

namespace {
QString driverJobKey(int index) { return QStringLiteral("driver:%1").arg(index); }
} // namespace

QVariantList Hub::drivers() const
{
    QVariantList out;
    for (int i = 0; i < m_gpus.size(); ++i) {
        const Gpu &g = m_gpus[i];
        QString title = g.name, detail, state = QStringLiteral("in-use");
        bool recommended = false;
        // the branch installed now (one at a time), and the one that runs (by its version)
        const QStringList choices = driverChoices(g);
        QString installed, running;
        const QString runningMajor = m_nvidiaVersion.section(QLatin1Char('.'), 0, 0);
        for (const QString &f : choices) {
            if (m_driverPackages.contains(driverPackage(f)))
                installed = f;
            const QString v = m_driverVersion.value(driverPackage(f));
            if (g.driver == QLatin1String("nvidia") && !runningMajor.isEmpty() && v.section(QLatin1Char('.'), 0, 0) == runningMajor)
                running = f;
        }
        // a failure of either branch: a failed switch counts as much as a failed first install (review 20 Dec)
        bool failedBranch = false;
        for (const QString &f : choices)
            failedBranch = failedBranch || m_driverFailed.contains(driverPackage(f));
        if (g.vendor == QLatin1String("nvidia") && g.driver == QLatin1String("nvidia") && !(failedBranch && installed.isEmpty())) {
            title = QStringLiteral("NVIDIA driver");
            detail = QStringLiteral("For your %1").arg(g.name);
            // another branch is installed than the one that runs: a switch waits for the restart
            if (!installed.isEmpty() && !running.isEmpty() && installed != running) {
                state = QStringLiteral("restart");
                detail = QStringLiteral("Restart your PC to finish switching drivers");
            }
        } else if (g.vendor == QLatin1String("nvidia") && !g.flavour.isEmpty()) {
            title = QStringLiteral("NVIDIA driver");
            recommended = true;
            // there: this card's branch, or the other one it was switched to
            const bool there = !installed.isEmpty(), available = m_driverAvailable.value(driverPackage(g.flavour));
            // the restart RoninHub asked for after a driver install, not one for an app (review 20 Dec)
            const bool driverRestart = m_restartReason.contains(QLatin1String("NVIDIA driver"));
            // Secure Boot before a failed or a half installed driver: with it on the module can't
            // load, so "Try again" would install one that doesn't load and "Restart" would be asked
            // for ever (independent audit of main 2026-12-16)
            if (!there && !available) {
                state = QStringLiteral("coming");
                detail = QStringLiteral("The NVIDIA driver comes in a RoninOS update soon");
            } else if (m_secureBoot) {
                state = QStringLiteral("secure-boot");
                detail = QStringLiteral("Turn off Secure Boot in your PC's settings to use it");
            } else if (failedBranch && available) {
                // the install failed: never "restart to finish"; it can be tried again
                state = QStringLiteral("install");
                detail = QStringLiteral("Couldn't install it. Try again.");
            } else if (there && (driverRestart || m_driverThisBoot.contains(driverPackage(installed)))) {
                state = QStringLiteral("restart");
                detail = QStringLiteral("Restart your PC to finish installing it");
            } else if (there) {
                // installed before this boot (by RoninHub, another user, or the installer), and the card still
                // runs on the basic driver: asking for a restart again would never end (audit 19 Dec)
                state = QStringLiteral("install");
                detail = QStringLiteral("It's installed but didn't start. Install it again, then restart.");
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
        // which driver runs now, and (with Install) which one goes in
        QString inUse, willInstall;
        if (g.vendor == QLatin1String("nvidia")) {
            if (g.driver == QLatin1String("nouveau"))
                inUse = QStringLiteral("nouveau (open source, basic)");
            else if (g.driver == QLatin1String("nvidia"))
                inUse = (m_nvidiaVersion.isEmpty() ? QStringLiteral("NVIDIA") : QStringLiteral("NVIDIA ") + m_nvidiaVersion)
                        + (running.isEmpty() ? QString() : modulesOf(running));
        }
        // the branches to choose from, when the card runs more than one (owner 19 Dec)
        QVariantList choiceList;
        // only once a branch is installed: before that Install is the one way in (review 20 Dec)
        if (choices.size() > 1 && !m_secureBoot && !installed.isEmpty())
            for (const QString &f : choices) {
                if (!m_driverAvailable.value(driverPackage(f)))
                    continue;
                const QString v = m_driverVersion.value(driverPackage(f));
                choiceList << QVariantMap{
                    {QStringLiteral("key"), f},
                    {QStringLiteral("label"), (v.isEmpty() ? QStringLiteral("NVIDIA") : QStringLiteral("NVIDIA ") + v) + modulesOf(f)},
                    {QStringLiteral("detail"), f == g.flavour ? QStringLiteral("The newest, made for this card")
                                                               : QStringLiteral("An older branch, for a game or app that has trouble with the newest")},
                    {QStringLiteral("current"), f == installed},
                    {QStringLiteral("recommended"), f == g.flavour}};
            }
        if (state == QLatin1String("install")) {
            const QString f = driverToInstall(g);
            const QString version = m_driverVersion.value(driverPackage(f));
            willInstall = (version.isEmpty() ? QStringLiteral("NVIDIA") : QStringLiteral("NVIDIA ") + version)
                          + (f == QLatin1String("nvidia") ? QStringLiteral(" (open kernel modules)") : QStringLiteral(" (proprietary kernel modules)"));
        }
        const auto job = m_jobs.value(driverJobKey(i));
        out << QVariantMap{{QStringLiteral("title"), title},         {QStringLiteral("detail"), detail},
                           {QStringLiteral("inUse"), inUse},         {QStringLiteral("willInstall"), willInstall},
                           {QStringLiteral("state"), state},         {QStringLiteral("recommended"), recommended},
                           {QStringLiteral("vendor"), g.vendor},     {QStringLiteral("status"), job.first},
                           {QStringLiteral("percent"), job.second},  {QStringLiteral("choices"), choiceList},
                           {QStringLiteral("failed"), (!g.flavour.isEmpty() && failedBranch)
                                                          || detail.startsWith(QStringLiteral("It's installed but didn't start"))}};
    }
    return out;
}

void Hub::installDriver(int index)
{
    if (index < 0 || index >= m_gpus.size() || drivers().value(index).toMap().value(QStringLiteral("state")) != QLatin1String("install"))
        return;
    startDriver(index, driverToInstall(m_gpus[index]));
}

// what Install puts in: the branch installed already when it didn't start (put in again as it is,
// review 20 Dec), otherwise the one made for the card
QString Hub::driverToInstall(const Gpu &g) const
{
    // the branch already in, while apt still has it (second review 20 Dec)
    for (const QString &f : driverChoices(g))
        if (m_driverPackages.contains(driverPackage(f)) && m_driverAvailable.value(driverPackage(f)))
            return f;
    return g.flavour;
}

void Hub::switchDriver(int index, const QString &flavour)
{
    if (index < 0 || index >= m_gpus.size() || m_jobs.contains(driverJobKey(index)))
        return;
    for (const QVariant &c : drivers().value(index).toMap().value(QStringLiteral("choices")).toList())
        if (c.toMap().value(QStringLiteral("key")).toString() == flavour && !c.toMap().value(QStringLiteral("current")).toBool()) {
            startDriver(index, flavour);
            return;
        }
}

void Hub::startDriver(int index, const QString &flavour)
{
    enqueue({driverJobKey(index), [this, flavour]() -> Job * { return m_debs->installDriver(flavour); }, [this, flavour](bool ok) {
        // the helper has already written or cleared the system's mark; this is what shows now. Turned
        // away because DKMS builds nothing: nothing was tried, so no failed install (audit of main 16d13ae)
        if (ok) {
            m_driverFailed.remove(driverPackage(flavour));
            // put in since this boot: it waits for the restart whatever asks for one next (second
            // review 20 Dec: a staged update's reason took the place of the driver's)
            m_driverThisBoot.insert(driverPackage(flavour));
        } else if (m_doneRefusal != QLatin1String("DkmsAutoinstallOff") && !m_doneCancelled)   // taken back before it began
            m_driverFailed.insert(driverPackage(flavour));
        refreshInstalled();
        if (ok)
            needRestart(QStringLiteral("Restart your PC to finish installing the NVIDIA driver"));
    }});
}

void Hub::setFirmware(IFirmware *firmware)
{
    delete m_firmware;
    m_firmware = firmware;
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
    if (!f.replaces.isEmpty())
        warnings << QStringLiteral("It includes %1, so the %2 removed.")
                        .arg(nameList(f.replaces), f.replaces.size() == 1 ? QStringLiteral("one you have is") : QStringLiteral("ones you have are"));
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
        {QStringLiteral("job"), fileKey(f.path)},
        {QStringLiteral("status"), job.first},
        {QStringLiteral("percent"), job.second},
        {QStringLiteral("installed"), m_fileInstalled},
    };
}

void Hub::openFile(const QString &path)
{
    m_fileInfo = FileInfo{};
    m_fileInfo.path = path;
    m_fileInstalled = m_fileSeen = false;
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
            if (info.path != m_fileInfo.path) {
                readFile();  // another file was opened meanwhile
                return;
            }
            m_fileInfo = info;
            m_fileState = info.error.isEmpty() ? QStringLiteral("ready") : QStringLiteral("error");
            emit fileChanged();
        });
    }
    if (!m_fileWatcher->isRunning())
        readFile();  // else when that one ends
}

// Reading a .deb runs dpkg and apt; a .flatpakref asks its server: never on the UI thread.
void Hub::readFile()
{
    m_fileWatcher->setFuture(QtConcurrent::run([files = m_files, path = m_fileInfo.path] { return files->inspect(path); }));
}

// What the opened file installed is still installed.
bool Hub::fileIsThere() const
{
    switch (m_fileInfo.kind) {
    case FileKind::Deb:
        return m_installedDebs.contains(m_fileInfo.id);
    case FileKind::FlatpakBundle:
    case FileKind::FlatpakRef:
        return std::any_of(m_installedFlatpaks.begin(), m_installedFlatpaks.end(), [this](const auto &f) { return f.id == m_fileInfo.id; });
    case FileKind::AppImage:
        return std::any_of(m_appImages.begin(), m_appImages.end(), [this](const auto &a) {
            return a.id == m_fileInfo.id || a.id.startsWith(m_fileInfo.id + QLatin1Char('-'));
        });
    default:
        return false;
    }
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
    Pending job{fileKey(f.path), start, [this, f, path = f.path, name = f.name, deb = f.kind == FileKind::Deb](bool ok) {
        if (ok && f.kind != FileKind::AppImage)
            rememberFileApp(f);
        if (ok && deb)
            restartIfRequired(name);
        if (ok && path == m_fileInfo.path)
            m_fileInstalled = true;
        refreshInstalled();
        emit fileChanged();
    }};
    job.doneTitle = QStringLiteral("%1 is installed").arg(f.name);
    job.failTitle = QStringLiteral("Couldn't install %1").arg(f.name);
    job.page = QStringLiteral("library");
    enqueue(job);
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
    if (!jobStatus(QStringLiteral("source:") + file).isEmpty())   // a second click
        return;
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

void Hub::setNotifier(INotifier *notifier)
{
    delete m_notifier;
    m_notifier = notifier;
}

void Hub::setCommands(ICommands *commands)
{
    delete m_commands;
    m_commands = commands;
}

// "<boot id>\n<reason>": a restart is needed until the boot id changes.
void Hub::setRestartState(const QString &file, const QString &bootId)
{
    m_restartFile = file;
    m_bootId = bootId;
    QFile f(file);
    QString reason;
    if (f.open(QIODevice::ReadOnly)) {
        const QStringList lines = QString::fromUtf8(f.readAll()).split(QLatin1Char('\n'));
        if (lines.size() >= 2 && !bootId.isEmpty() && lines.at(0) == bootId)
            reason = lines.at(1);
    }
    if (reason.isEmpty() && f.exists())
        QFile::remove(file);
    if (reason != m_restartReason) {
        m_restartReason = reason;
        emit restartChanged();
    }
}

void Hub::setWelcomeState(const QString &file)
{
    m_welcomeFile = file;
    const bool seen = QFileInfo::exists(file);
    if (seen != m_welcomeSeen) {
        m_welcomeSeen = seen;
        emit welcomeChanged();
    }
}

// Continue always lets you in; saving the flag is best effort (a later open shows the welcome
// again if it couldn't be saved).
void Hub::finishWelcome()
{
    if (!m_welcomeFile.isEmpty()) {
        QDir().mkpath(QFileInfo(m_welcomeFile).absolutePath());
        QSaveFile f(m_welcomeFile);
        if (f.open(QIODevice::WriteOnly)) {
            f.write("seen\n");
            f.commit();
        }
    }
    if (!m_welcomeSeen) {
        m_welcomeSeen = true;
        emit welcomeChanged();
    }
}

void Hub::restartIfRequired(const QString &name)
{
    if (QFileInfo::exists(m_rebootRequired))
        needRestart(QStringLiteral("Restart your PC to finish installing %1").arg(name));
}

void Hub::needRestart(const QString &reason)
{
    m_restartReason = reason;
    if (!m_restartFile.isEmpty()) {
        QDir().mkpath(QFileInfo(m_restartFile).absolutePath());
        QSaveFile f(m_restartFile);
        if (f.open(QIODevice::WriteOnly)) {
            f.write((m_bootId + QLatin1Char('\n') + reason + QLatin1Char('\n')).toUtf8());
            f.commit();
        }
    }
    emit restartChanged();
    writeStatus();
    emit restartAsked(reason);
    if (m_notifier) {
        // short title for the popup; "Restart your PC to finish X" becomes "To finish X." in the text
        static const QString lead = QStringLiteral("Restart your PC ");
        QString why = reason.startsWith(lead) ? reason.mid(lead.size()) : reason;
        if (!why.isEmpty())
            why = why.at(0).toUpper() + why.mid(1) + QStringLiteral(". ");
        m_notifier->notify(QStringLiteral("Restart your PC"), why + QStringLiteral("Save your work first."), QStringLiteral("Restart now"),
                           [this] { restartNow(); });
    }
}

void Hub::restartNow()
{
    // A restart cuts off whatever is installing or updating.
    if (busy() || (m_debs && m_debs->systemBusy())) {
        setMessage(QStringLiteral("RoninHub is still working. Restart when it's done."));
        return;
    }
    if (!m_commands) {
        restartCleared();
        return;
    }
    // The open apps are asked to close first; one with something unsaved holds the restart up until the
    // person answers. 1: they stay. Anything else, this step missing too: restart.
    m_commands->start(QStringLiteral("/usr/libexec/roninos/leave"),
                      {QStringLiteral("reboot"), QStringLiteral("--keep"), QStringLiteral("org.roninos.Hub")},
                      [hub = QPointer<Hub>(this)](int code) {
                          if (hub && code != 1)
                              hub->restartCleared();
                      });
}

void Hub::restartCleared()
{
    if (busy() || (m_debs && m_debs->systemBusy())) {   // started while the apps were closing
        setMessage(QStringLiteral("RoninHub is still working. Restart when it's done."));
        return;
    }
    // A downloaded RoninOS update installs during this restart, with no desktop running.
    if (m_debs && m_debs->staged()) {
        enqueue({QStringLiteral("restart"), [this] { return m_debs->restartToUpdate(); }, [](bool) {}});
        return;
    }
    if (m_commands)
        m_commands->start(QStringLiteral("systemctl"), {QStringLiteral("reboot")});
}

// "ok" / "failed\t<why>" / "skipped\t<why>", then "kept-kernel\t<version>\t<why>" lines.
void Hub::setOfflineResult(const QString &resultFile, const QString &seenFile, bool background)
{
    QFile f(resultFile);
    if (!f.open(QIODevice::ReadOnly))
        return;
    const QString stamp = QString::number(QFileInfo(f).lastModified().toMSecsSinceEpoch());
    QFile seen(seenFile);
    if (seen.open(QIODevice::ReadOnly) && QString::fromUtf8(seen.readAll()).trimmed() == stamp)
        return;
    seen.close();
    QString text;
    for (const QString &line : QString::fromUtf8(f.readAll()).split(QLatin1Char('\n'), Qt::SkipEmptyParts)) {
        const QStringList parts = line.split(QLatin1Char('\t'));
        if (parts.first() == QLatin1String("ok") && text.isEmpty())
            text = QStringLiteral("RoninOS was updated.");
        else if ((parts.first() == QLatin1String("failed") || parts.first() == QLatin1String("skipped")) && parts.size() > 1)
            text = parts.at(1);
        else if (parts.first() == QLatin1String("kept-kernel") && parts.size() > 2)
            text = text.isEmpty() || text == QLatin1String("RoninOS was updated.") ? parts.at(2) : text + QLatin1Char(' ') + parts.at(2);
    }
    QDir().mkpath(QFileInfo(seenFile).absolutePath());
    QSaveFile out(seenFile);
    if (out.open(QIODevice::WriteOnly)) {
        out.write(stamp.toUtf8());
        out.commit();
    }
    if (text.isEmpty())
        return;
    if (background && m_notifier)   // no window: a notification, whatever the window state says
        m_notifier->notify(QStringLiteral("RoninOS update"), text, QStringLiteral("Open RoninHub"),
                           [this] { openPage(QStringLiteral("updates"), {}); });
    else
        setMessage(text);
}

// --- the bar's updates icon and notifications ---

void Hub::writeStatus()
{
    // no system bus at all: nothing was looked at, so the bar keeps its last state and time
    if (m_statusFile.isEmpty() || (m_debs && !m_debs->systemAvailable()))
        return;
    const bool restart = !m_restartReason.isEmpty() || m_systemStaged || (!m_rebootRequired.isEmpty() && QFileInfo::exists(m_rebootRequired));
    int count = int(m_updates->rows().size());
    qint64 checked = m_checkedAt;
    bool failed = m_listFailed;
    bool offline = m_listOffline;
    if (m_listFailed || !m_listChecked) {
        // failed: what the last check that worked said stays, marked as failed since
        // no check (a list read without a refresh): the last check's time and word stay
        QFile old(m_statusFile);
        if (old.open(QIODevice::ReadOnly)) {
            const QJsonObject before = QJsonDocument::fromJson(old.readAll()).object();
            if (!m_listChecked) {
                failed = before.value(QStringLiteral("failed")).toBool();
                offline = failed && before.value(QStringLiteral("offline")).toBool();
            }
            if (before.contains(QStringLiteral("count"))) {
                if (failed)
                    count = before.value(QStringLiteral("count")).toInt();
                checked = before.value(QStringLiteral("checked")).toInteger();
            }
        }
    }
    const QJsonObject status{{QStringLiteral("count"), count},
                             {QStringLiteral("restart"), restart},
                             {QStringLiteral("checked"), checked},
                             {QStringLiteral("failed"), failed},
                             {QStringLiteral("offline"), offline}};
    QDir().mkpath(QFileInfo(m_statusFile).absolutePath());
    QSaveFile f(m_statusFile);  // a temporary file, renamed over the old one
    if (f.open(QIODevice::WriteOnly)) {
        f.write(QJsonDocument(status).toJson(QJsonDocument::Compact) + '\n');
        f.commit();
    }
}

// No internet as NetworkManager sees it: no connection, or one that reaches only the local network
// or a captive portal. Unknown (no NetworkManager, no backend) counts as online, so a failure is
// never hidden for want of an answer.
bool Hub::online() const
{
    if (m_onlineProbe)
        return m_onlineProbe();
    if (!QNetworkInformation::instance() && !QNetworkInformation::loadBackendByFeatures(QNetworkInformation::Feature::Reachability))
        return true;
    const auto r = QNetworkInformation::instance()->reachability();
    return r == QNetworkInformation::Reachability::Online || r == QNetworkInformation::Reachability::Unknown;
}

void Hub::checkInBackground()
{
    m_backgroundCheck = true;
    checkUpdates();
}

// "Updates available" only when there are more than the last check said, so not on every check.
void Hub::announceMoreUpdates()
{
    if (m_statusFile.isEmpty())
        return;
    const QString seenFile = QFileInfo(m_statusFile).absolutePath() + QStringLiteral("/announced");
    QFile seen(seenFile);
    const int before = seen.open(QIODevice::ReadOnly) ? seen.readAll().trimmed().toInt() : 0;
    seen.close();
    const auto rows = m_updates->rows();
    if (QSaveFile f(seenFile); f.open(QIODevice::WriteOnly)) {
        f.write(QByteArray::number(rows.size()));
        f.commit();
    }
    if (rows.size() <= before || !m_notifier)
        return;
    QStringList names;
    for (const auto &r : rows)
        names << r.name;
    QString body = names.mid(0, 4).join(QStringLiteral(", "));
    if (names.size() > 4)
        body += QStringLiteral(" and %1 more").arg(names.size() - 4);
    m_notifier->notifyUpdates(body, [this] { openPage(QStringLiteral("updates"), {}); });
}

void Hub::announce(const QString &title, const QString &body, const QString &page, const QString &app)
{
    if (m_windowActive || !m_notifier)
        return;
    m_notifier->notify(title, body, QStringLiteral("Open RoninHub"), [this, page, app] { openPage(page, app); });
}

QStringList pageLaunchCommand(const QString &page, bool haveSystemdRun)
{
    QStringList cmd{QStringLiteral("roninhub"), QStringLiteral("--page"), page};
    if (haveSystemdRun)
        cmd = QStringList{QStringLiteral("systemd-run"), QStringLiteral("--user"), QStringLiteral("--scope"), QStringLiteral("--quiet"),
                          QStringLiteral("--collect")} + cmd;
    return cmd;
}

void Hub::openPage(const QString &page, const QString &app)
{
    if (m_pageOpener) {
        m_pageOpener(page, app);
        return;
    }
    // from the background check: RoninHub opens on that page, or the open one shows it
    QStringList cmd = pageLaunchCommand(page, !QStandardPaths::findExecutable(QStringLiteral("systemd-run")).isEmpty());
    const QString program = cmd.takeFirst();
    QProcess::startDetached(program, cmd);
}

void Hub::mark(const QString &event) const { timingMark(event); }

// audit 2026-12-16 (sixth): a failed driver install that the helper couldn't take out again still
// offers "Try again" after RoninHub is opened again. The mark is the system's (second audit of main
// 2026-12-16): the helper keeps it in /var/lib/roninhub/driver-failed, every user's RoninHub reads it.
void Hub::setDriverFailedFile(const QString &file)
{
    m_driverFailedFile = file;
    readDriverFailed();
}

void Hub::readDriverFailed()
{
    if (m_driverFailedFile.isEmpty())
        return;
    // the file as it is now: a mark the helper took away (an install that worked, maybe another
    // user's) goes here too, not only the ones it adds (audit of main 16d13ae)
    QSet<QString> marks;
    QFile f(m_driverFailedFile);
    if (f.open(QIODevice::ReadOnly))
        for (const QString &line : QString::fromUtf8(f.readAll()).split(QLatin1Char('\n'), Qt::SkipEmptyParts))
            marks.insert(line.trimmed());
    for (const QString &gone : m_driverFailedMarks - marks)
        m_driverFailed.remove(gone);
    m_driverFailed += marks;
    m_driverFailedMarks = marks;
}
