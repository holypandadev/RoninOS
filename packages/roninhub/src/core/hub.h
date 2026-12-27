#pragma once
#include <QFutureWatcher>
#include <QSet>
#include <QObject>
#include <QPointer>
#include <QThreadPool>
#include <QVariantMap>
#include <atomic>
#include <functional>
#include "version.h"

#include "applistmodel.h"
#include "backends.h"
#include "commands.h"
#include "notifier.h"
#include "gpu.h"
#include "catalog.h"
#include "extrapackages.h"

// The command that opens RoninHub on a page; in a scope of its own when systemd-run is there.
QStringList pageLaunchCommand(const QString &page, bool haveSystemdRun);

class QTimer;

// What RoninHub's screens talk to: the catalogue, installed apps, updates, and one queue of jobs
// (one install, remove or update runs at a time; the rest wait).
class Hub : public QObject
{
    Q_OBJECT
    Q_PROPERTY(AppListModel *discover READ discover CONSTANT)
    Q_PROPERTY(QStringList featured READ featured NOTIFY featuredChanged)  // the banner's apps
    Q_PROPERTY(int revision READ revision NOTIFY revisionChanged)
    Q_PROPERTY(QString waitingJob READ waitingJob NOTIFY revisionChanged)        // the one whose turn hasn't come: it can be taken back
    Q_PROPERTY(QString waitingProgram READ waitingProgram NOTIFY revisionChanged)  // the same, for a program a plugin needs
    // the app Open started, until its window takes the focus (or 10 s): its button says "Opening"
    Q_PROPERTY(QString opening READ opening NOTIFY openingChanged)
    Q_PROPERTY(QString version READ version CONSTANT)  // RoninHub's own
    Q_PROPERTY(qint64 freeSpace READ freeSpace NOTIFY installedChanged)
    Q_PROPERTY(AppListModel *searchResults READ searchResults CONSTANT)
    Q_PROPERTY(AppListModel *library READ library CONSTANT)
    Q_PROPERTY(AppListModel *updates READ updates CONSTANT)
    Q_PROPERTY(int updateCount READ updateCount NOTIFY updatesChanged)
    Q_PROPERTY(qint64 updateSize READ updateSize NOTIFY updatesChanged)
    Q_PROPERTY(QString updatesBring READ updatesBring NOTIFY updatesChanged)
    Q_PROPERTY(bool restartNeeded READ restartNeeded NOTIFY updatesChanged)
    Q_PROPERTY(bool systemStaged READ systemStaged NOTIFY updatesChanged)
    Q_PROPERTY(QString updatesState READ updatesState NOTIFY updatesChanged)
    // Why the last check found nothing it could trust; empty when it worked.
    Q_PROPERTY(QString updatesError READ updatesError NOTIFY updatesChanged)
    Q_PROPERTY(QString state READ state NOTIFY stateChanged)
    Q_PROPERTY(QString message READ message NOTIFY messageChanged)
    Q_PROPERTY(QString loadProblem READ loadProblem NOTIFY loadProblemChanged)   // why there are no apps to show
    Q_PROPERTY(QString category READ category NOTIFY categoryChanged)
    Q_PROPERTY(QStringList categories READ categories CONSTANT)
    Q_PROPERTY(int installedApps READ installedApps NOTIFY installedChanged)
    Q_PROPERTY(int installedAddons READ installedAddons NOTIFY installedChanged)
    Q_PROPERTY(QVariantMap file READ file NOTIFY fileChanged)
    Q_PROPERTY(QStringList skippedSources READ skippedSources NOTIFY updatesChanged)
    // Choosing updates: how many rows are chosen; the packages a choice also needs (asked before
    // anything runs); why a choice can't be installed.
    Q_PROPERTY(int selectedUpdateCount READ selectedUpdateCount NOTIFY updatesChanged)
    Q_PROPERTY(QStringList dependencyPrompt READ dependencyPrompt NOTIFY updatesChanged)
    Q_PROPERTY(QString selectionProblem READ selectionProblem NOTIFY updatesChanged)
    // Installed apps nobody maintains any more: {"id", "name", "text", "replacement", "replacementName"}.
    Q_PROPERTY(QVariantList abandoned READ abandoned NOTIFY installedChanged)
    Q_PROPERTY(QVariantList sources READ sources NOTIFY installedChanged)
    // The Drivers card: one map per graphics card (title, detail, state, recommended, status, percent).
    Q_PROPERTY(QVariantList drivers READ drivers NOTIFY revisionChanged)
    Q_PROPERTY(QString restartReason READ restartReason NOTIFY restartChanged)
    Q_PROPERTY(bool welcomeSeen READ welcomeSeen NOTIFY welcomeChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)
public:
    using Loader = std::function<bool(Catalog &)>;
    // Takes ownership of the backends.
    Hub(IFlatpak *flatpak, IDebs *debs, Loader loader, QObject *parent = nullptr);
    ~Hub() override;

    AppListModel *discover() const { return m_discover; }
    QStringList featured() const { return m_banner; }
    int revision() const { return m_revision; }  // changes whenever app() could answer differently
    QString version() const { return roninhubVersion(); }
    qint64 freeSpace() const;
    AppListModel *searchResults() const { return m_search; }
    AppListModel *library() const { return m_library; }
    AppListModel *updates() const { return m_updates; }
    int updateCount() const { return int(m_updates->rows().size()); }
    // Update rows in one group of the Updates page ("system", "apps", "drivers").
    Q_INVOKABLE int updateRowsIn(const QString &group) const;
    qint64 updateSize() const;
    QString updatesBring() const;
    bool restartNeeded() const { return m_systemUpgrades > 0; }
    bool systemStaged() const { return m_systemStaged; }
    // "checking" also while the first list is read: nothing is known yet, so not "up to date"
    QString updatesError() const { return m_updatesError; }
    bool listFailed() const { return m_listFailed; }  // the last check couldn't read the system's list
    bool checkTurnedAway() const { return m_checkTurnedAway; }  // the last check wasn't made: the helper was busy
    QString updatesState() const { return m_updatesState.isEmpty() && m_firstListPending ? QStringLiteral("checking") : m_updatesState; }
    QString state() const { return m_state; }
    QString loadProblem() const { return m_loadProblem; }
    QString message() const { return m_message; }
    QString category() const { return m_category; }
    QStringList categories() const;
    int installedApps() const;
    int installedAddons() const;
    const Catalog &catalog() const { return m_catalog; }
    void setFiles(IFiles *files);  // takes ownership
    void setMachine(IMachine *machine);  // takes ownership
    void setFirmware(IFirmware *firmware);  // takes ownership
    // The restart notice: notifications, the command that restarts, /run/reboot-required and
    // where "a restart is needed" is kept for this boot (boot id: /proc/sys/kernel/random/boot_id).
    void setNotifier(INotifier *notifier);  // takes ownership
    INotifier *notifier() const { return m_notifier; }
    void setCommands(ICommands *commands);  // takes ownership
    void setRebootRequiredPath(const QString &path) { m_rebootRequired = path; }
    void setRestartState(const QString &file, const QString &bootId);
    // Driver packages whose install failed, kept across restarts of RoninHub (one per line).
    void setDriverFailedFile(const QString &file);
    // What dpkg and flatpak write at each change: apps installed or removed outside RoninHub show
    // here at once (`root`: where their folders are looked for, `settleMs`: how long they are quiet).
    void watchInstalled(const QString &root, const QStringList &files, int settleMs = 1000);
    // The welcome on the first open: due until Continue writes <file>. No file set: no welcome.
    void setWelcomeState(const QString &file);
    bool welcomeSeen() const { return m_welcomeSeen; }
    Q_INVOKABLE void finishWelcome();
    // The offline update's result (root's file) and where this user keeps which one was said.
    // background: the timer's check, with no window: the result is said as a notification.
    void setOfflineResult(const QString &resultFile, const QString &seenFile, bool background = false);
    QString restartReason() const { return m_restartReason; }
    IDebs *debs() const { return m_debs; }
    // A disk with apps came or went, or new apps go to another one.
    Q_INVOKABLE void disksChanged() { refreshInstalled(); }
    Q_INVOKABLE void restartNow();
    Q_INVOKABLE void mark(const QString &event) const;  // RONINHUB_TIMING marks from the pages
    // updates.json for the bar's updates icon: {"count", "restart", "checked", "failed", "offline"}.
    void setStatusFile(const QString &file) { m_statusFile = file; }
    // whether the PC reaches the internet now; by default NetworkManager's word (QNetworkInformation)
    void setOnlineProbe(std::function<bool()> probe) { m_onlineProbe = std::move(probe); }
    // Opens a page: in the app, that page; from the background check, `roninhub --page`.
    void setPageOpener(std::function<void(const QString &page, const QString &app)> opener) { m_pageOpener = std::move(opener); }
    Q_INVOKABLE void setWindowActive(bool active);
    QString opening() const { return m_opening; }
    // The timer's check: fetch the lists, write the status file, say "Updates available" when there are more.
    void checkInBackground();
    // The timer's check, another process, found some while the Updates page is in view: it reads them too.
    void updatesFoundElsewhere();

private:
    void needRestart(const QString &reason);
    void restartCleared();  // the open apps closed, or the person chose to restart anyway
    void restartIfRequired(const QString &name);  // after a .deb job: /run/reboot-required asks for one

public:
    QVariantList drivers() const;
    Q_INVOKABLE void installDriver(int index);
    // another driver branch the card can run (a choice of drivers()[index]["choices"])
    Q_INVOKABLE void switchDriver(int index, const QString &flavour);

    // A downloaded file (double-clicked): its page, installing it, opening it afterwards.
    QVariantMap file() const;
    Q_INVOKABLE void openFile(const QString &path);
    Q_INVOKABLE void installFile();
    Q_INVOKABLE bool openInstalledFile();

    // Apt sources from outside RoninOS (Library → App sources), and the ones the last batch skipped.
    QStringList skippedSources() const { return m_skipped; }
    QVariantList sources() const;
    Q_INVOKABLE void removeSource(const QString &file);

    Q_INVOKABLE void load();
    Q_INVOKABLE void start();   // load, and fetch the app data first if there is none yet
    Q_INVOKABLE void retry();   // fetch app data again, then load
    void setCatalogTimeout(int ms) { m_catalogTimeout = ms; }
    Q_INVOKABLE void search(const QString &text);
    Q_INVOKABLE void showCategory(const QString &category);
    Q_INVOKABLE QVariantMap app(const QString &id) const;
    Q_INVOKABLE void install(const QString &id, const QString &kind);
    // deleteData: what a Flatpak app keeps in the home folder goes to the trash too.
    Q_INVOKABLE void remove(const QString &id, const QString &kind, bool deleteData = false);
    // Stops an install, or takes it out of the queue. A .deb that is going in can't be stopped.
    Q_INVOKABLE bool canCancel(const QString &id) const;
    QString waitingJob() const;
    QString waitingProgram() const { return m_runningPage == QLatin1String("extras") ? waitingJob() : QString(); }
    bool lastWasCancelled() const { return m_doneCancelled; }  // for a job's done: the person took it back
    Q_INVOKABLE void cancel(const QString &id);
    // What a store app's page says before installing it: readDetails() looks it up in the background,
    // then revision changes. {"known", "download", "permissions"}
    Q_INVOKABLE void readDetails(const QString &appId);
    Q_INVOKABLE QVariantMap details(const QString &appId) const;
    QVariantList abandoned() const;
    // One firmware, never with the other updates: the page says first what it takes.
    Q_INVOKABLE void installFirmware(const QString &device);
    Q_INVOKABLE QVariantMap firmware(const QString &device) const;
    // Programs a plugin needs, one after another behind what RoninHub is doing.
    void installPrograms(const QStringList &packages, std::function<void(bool ok)> done);
    QSet<QString> installedPackages() const;
    // The ones RoninHub installed for plugins, which can go: never what was there before or, with more people
    // on this PC, anything.
    QSet<QString> removablePrograms(const QString &passwdFile = QStringLiteral("/etc/passwd")) const;
    void removePrograms(const QStringList &packages, std::function<void(const QStringList &gone)> done, const QStringList &gone = {});
    // An installed Flatpak app's add-ons: readAddons() looks them up in the background, then revision changes.
    Q_INVOKABLE void readAddons(const QString &appId);
    Q_INVOKABLE QVariantList addons(const QString &appId) const;
    Q_INVOKABLE QVariantList programAddons(const QString &appId) const;
    Q_INVOKABLE void changeProgramAddon(const QString &appId, const QString &package, bool install);
    Q_INVOKABLE void installAddon(const QString &appId, const QString &addonId);
    Q_INVOKABLE void removeAddon(const QString &appId, const QString &addonId);
    // False for a .deb that is part of RoninOS (the protected list): Library offers no Remove for it.
    Q_INVOKABLE bool removable(const QString &id, const QString &kind) const;
    // What the remove question says: {"keeps": what stays, "open": the app is running}.
    Q_INVOKABLE QVariantMap removeInfo(const QString &id, const QString &kind) const;
    bool flatpakRunning(const QString &id) const;
    void afterFlatpakRemoval(bool ok, const QString &dataOf = {});
    Q_INVOKABLE bool open(const QString &id, const QString &kind);
    Q_INVOKABLE void checkUpdates();
    Q_INVOKABLE void updateAll();       // chooses every row first (the CLI)
    // Updates only the chosen rows (Updates page). A partial choice of system packages asks apt
    // first what it needs: a package left out that it needs is asked about (dependencyPrompt).
    Q_INVOKABLE void updateSelected();
    Q_INVOKABLE void setUpdateSelected(const QString &key, bool selected);
    Q_INVOKABLE void selectAllUpdates();
    Q_INVOKABLE void selectNoUpdates();
    Q_INVOKABLE void answerDependencies(bool yes);  // yes: choose them too and go on; no: nothing runs
    Q_INVOKABLE void dismissSelectionProblem();
    int selectedUpdateCount() const;
    QStringList dependencyPrompt() const { return m_dependencyPrompt; }
    QString selectionProblem() const { return m_selectionProblem; }
    Q_INVOKABLE void refreshUpdateList();  // in the background; updatesRefreshed() when done
    // Lets background work started here (the update check, reading a file) end, with the event
    // loop running; call before the program exits.
    // At most `ms`, then the network checks are told to stop.
    void settle(int ms = 120000);
    bool busy() const { return !m_running.isEmpty() || !m_queue.isEmpty(); }
    // A running job that reports nothing for this long is stopped, so the queue goes on (tests shorten it).
    void setStallTimeout(int ms) { m_stallMs = ms; }
    void setSweepFile(const QString &file);
    void setSweepDelays(int first, int last) { m_sweepMs = first; m_sweepAgainMs = last; }
    Q_INVOKABLE QString jobStatus(const QString &id) const;
    Q_INVOKABLE int jobPercent(const QString &id) const;
    Q_INVOKABLE void clearMessage();

signals:
    void featuredChanged();
    void openingChanged();
    void restartChanged();
    void busyChanged();
    void welcomeChanged();
    void restartAsked(const QString &reason);  // ask in the app: Restart now or Later
    void jobChanged(const QString &id, int percent, const QString &phase, const QString &status);
    void jobFinished(const QString &id, bool ok, const QString &message);
    void checked();
    void updatesChanged();
    void stateChanged();
    void loadProblemChanged();
    void messageChanged();
    void categoryChanged();
    void installedChanged();
    void idle();  // the job queue ran empty
    void revisionChanged();
    void updatesRefreshed();
    void fileChanged();

private:
    struct Pending {
        QString key;
        std::function<Job *()> start;
        std::function<void(bool ok)> done;
        // the notification when it ends while the window is behind (empty: none), and the page it opens
        QString doneTitle, failTitle, page, app;
        bool cancellable = false;   // the person may take it back
        bool flatpak = false;       // taken back halfway, what came with it goes too
        bool quiet = false;         // nobody asked for it: its failure isn't told
    };
    void announce(const QString &title, const QString &body, const QString &page, const QString &app = {});
    void openPage(const QString &page, const QString &app);
    bool hasFlatpakApps() const;
    QPair<QString, QString> installedLook(const QString &id) const;
    void fetchCatalogue();
    void writeStatus();
    void announceMoreUpdates();
    QString m_statusFile;
    std::function<bool()> m_onlineProbe;
    std::function<void(const QString &, const QString &)> m_pageOpener;
    bool m_windowActive = true;
    QString m_opening;
    int m_openingSerial = 0;
    void setOpening(const QString &id);
    bool m_backgroundCheck = false;
    bool m_firstListPending = false;
    bool m_listKnown = false;
    qint64 m_checkedAt = 0;
    bool m_listFailed = false;  // the last check couldn't read the system's list
    bool m_checkTurnedAway = false;
    bool m_listOffline = false; // ...because its refresh failed while the PC had no internet
    bool online() const;
    // the list on screen came from a check (a refresh first): only then does the bar get a new time
    // or "up to date"; a list read without one (RoninHub opening) keeps what the last check said
    bool m_listChecked = false;
    bool m_checkPending = false;  // a refresh ended: the next list read is that check's
    bool m_runIsCheck = false;    // the list read running now is a check's
    void enqueue(const Pending &p);
    void runNext();
    void setJob(const QString &key, const QString &status, int percent, const QString &phase = {});
    void setMessage(const QString &m);
    void setState(const QString &s);
    void refreshInstalled();
    void rebuildDiscover();
    void rebuildLibrary();
    struct UpdateLists {
        QList<UpgradeInfo> system;
        QList<InstalledFlatpak> apps;
        QStringList appImages;
        QList<SkippedSource> skipped;
        QString systemError;  // the system list could not be read
        QList<EndOfLife> endOfLife;
    };
    struct FirmwareRead {
        QList<FirmwareUpdate> updates;
        bool ok = false;
    };
    void readFirmware(bool refresh);
    void updatesRead();
    void applyUpdates(const UpdateLists &lists);
    void rebuildUpdateRows();
    void markUpdated(const QString &id);
    // What one press of Update runs: the chosen apps, and the system packages to stage.
    struct Choice {
        QList<InstalledFlatpak> apps;
        bool everyApp = false;      // no Flatpak row left out: the sweep for runtimes runs too
        QStringList appImages;
        QStringList system;         // packages to stage, with what already waits
        bool wholeBatch = false;    // every system package: the whole batch, as before
    };
    Choice currentChoice() const;
    void planThenRun(const Choice &choice);
    void runChoice(const Choice &choice);
    QList<InstalledFlatpak> m_appUpdates;
    QList<FirmwareUpdate> m_firmwareUpdates;
    bool m_firmwareKnown = false;
    bool m_foundElsewhere = false;   // updates the timer's check found, not read here yet
    bool m_firmwareReading = false, m_firmwareAgain = false, m_firmwareRefresh = false, m_listReading = false;   // until their end is dealt with
    QFutureWatcher<FirmwareRead> *m_firmwareWatcher = nullptr;
    QList<EndOfLife> m_endOfLife;
    QVariantMap endOfLifeOf(const QString &id) const;
    QSet<QString> m_unchecked;      // row keys left out; a new check chooses everything again
    QSet<QString> m_systemJobRows;  // row keys the running system download is for
    QSet<QString> m_updatedApps;    // ids updated since the list was read: they stay "Updated" until the next one
    QSet<QString> m_runKeys;        // row keys in the update that runs now: not chosen again meanwhile
    QStringList m_staged;           // packages in the staged batch
    QStringList m_dependencyPrompt;
    QString m_selectionProblem;
    Choice m_pendingChoice;
    QStringList m_pendingExtra;
    struct PlanResult {
        QList<UpgradeInfo> plan;
        QString error;
    };
    QFutureWatcher<PlanResult> *m_planWatcher = nullptr;
    QFutureWatcher<UpdateLists> *m_updatesWatcher = nullptr;
    bool m_refreshAgain = false;
    // The catalogue is read on a worker thread: Flathub's data takes seconds to parse.
    struct Loaded {
        Catalog catalog;
        bool ok = false;
    };
    void loadInBackground();
    void useCatalog(Catalog catalog, bool ok);
    QFutureWatcher<Loaded> *m_loadWatcher = nullptr;
    bool m_loadAgain = false;
    bool m_retryIfEmpty = false;
    QString m_loadProblem = QStringLiteral("Check your internet connection.");
    AppListModel::Row rowFor(const AppEntry &e) const;

    bool launchDesktopFile(const QString &file, const QString &id);
    bool firefoxIsDefaultBrowser() const;
    const InstalledFlatpak *onMissingDisk(const QString &id) const;
    IFiles *m_files = nullptr;
    IMachine *m_machine = nullptr;
    IFirmware *m_firmware = nullptr;
    QList<Gpu> m_gpus;          // read once per load()
    void startDriver(int index, const QString &flavour);
    QString driverToInstall(const Gpu &g) const;
    bool m_secureBoot = false;
    QSet<QString> m_driverPackages;  // RoninOS driver packages installed
    QSet<QString> m_driverFailed;    // driver packages whose install failed: the row offers it again
    QSet<QString> m_driverFailedMarks;   // the helper's marks at the last read of its file
    QString m_driverFailedFile;      // where m_driverFailed is kept between runs
    void readDriverFailed();
    FileInfo m_fileInfo;
    QString m_fileState;  // "", "checking", "ready", "error"
    bool m_fileInstalled = false;
    bool m_fileSeen = false;  // since then, found among what is installed
    bool fileIsThere() const;
    void readFile();
    QFutureWatcher<FileInfo> *m_fileWatcher = nullptr;
    QList<InstalledAppImage> m_appImages;
    QHash<QString, QStringList> m_fileDebs;  // package -> the apt sources it added
    QStringList m_appImageUpdates;
    QStringList m_skipped;
    QList<AptSource> m_sources;
    QString sourceName(const QString &file) const;
    static QString websiteUpdates();
    IFlatpak *m_flatpak;
    IDebs *m_debs;
    Loader m_loader;
    Catalog m_catalog;
    AppListModel *m_discover, *m_search, *m_library, *m_updates;
    int m_revision = 0;
    void bump();
    QList<InstalledFlatpak> m_installedFlatpaks;
    void updateAddons();
    void bringAddonsBack();
    const FlatpakAddon *addon(const QString &appId, const QString &addonId) const;
    QString addonName(const QString &addonId) const;
    QFutureWatcher<QList<FlatpakAddon>> *m_addonWatcher = nullptr;
    QString m_addonsWanted, m_addonsReading, m_addonsOf;   // the app asked for, being read, and read
    bool m_addonsAgain = false;                            // something was installed or removed meanwhile
    QList<FlatpakAddon> m_addons;
    void updateDetails();
    void readDebSize();   // of the app whose page is open
    QHash<QString, PackageSize> m_debSizes;   // by package, while RoninHub is open
    QSet<QString> m_sizeReads;
    // of their own: a server that doesn't answer never holds up the catalogue, the pages or the updates
    QThreadPool m_sizeThreads;
    std::atomic<bool> m_sizeStop{false};   // RoninHub closes
    QFutureWatcher<StoreDetails> *m_detailsWatcher = nullptr;
    QString m_detailsWanted, m_detailsReading, m_detailsOf;
    bool m_detailsAgain = false;   // asked for while one was being read
    StoreDetails m_details;
    QList<QFutureWatcher<QList<FlatpakAddon>> *> m_bringing;
    QStringList m_installedSeen;   // installedNow() at the last refresh
    QHash<QString, QString> m_installedDebs;  // store apps only
    QHash<QString, QStringList> m_added;      // add-ons RoninHub installed as packages
    QSet<QString> m_byArch;
    QList<ExtraPackage> m_extras = extraPackages();
    QList<UpgradeInfo> m_upgrades;
    QList<UpgradeInfo> m_newWithThem;  // packages new to the system that come with those
    int m_systemUpgrades = 0;
    INotifier *m_notifier = nullptr;
    ICommands *m_commands = nullptr;
    QString m_rebootRequired = QStringLiteral("/run/reboot-required");
    QString m_restartFile, m_bootId, m_restartReason;
    QString m_welcomeFile;
    bool m_welcomeSeen = true;
    QHash<QString, bool> m_driverAvailable;  // driver package -> some apt source has it
    QHash<QString, QString> m_driverVersion; // driver package -> the NVIDIA version it installs ("620.70.10")
    QString m_nvidiaVersion;                 // the NVIDIA module loaded now; empty: none
    QSet<QString> m_driverThisBoot;          // driver packages installed since this boot: they wait for a restart
    bool m_systemStaged = false;
    QString m_updatesState;  // "", "checking", "updating", "done"
    QString m_updatesError;
    bool m_refreshFailed = false;
    bool m_refreshNoNetwork = false;  // ...for want of a network, as apt saw it
    bool m_refreshNoRoom = false;     // ...or for want of space on the disk
    bool m_refreshNotAllowed = false; // the helper said this user may not refresh: the system's lists are read
    qint64 m_runFetchedAt = 0;        // that check's time: when the system last checked (0: now)
    qint64 m_pendingFetchedAt = 0;    // ...for the check about to be read
    QString m_doneRefusal;            // why the helper turned the job that just ended away ("Busy", "NotAllowed")
    QString m_doneMessage;            // the message of the job that just ended
    QString m_state = QStringLiteral("loading");
    int m_catalogTimeout = 45000;
    bool m_catalogRefreshing = false;
    QTimer *m_catalogDeadline = nullptr;
    QString m_message, m_category, m_searchText;
    QStringList m_featured, m_banner;
    QSet<QString> m_protected;   // /usr/share/roninhub/protected-packages: never removed
    QSet<QString> m_preinstalled;   // /usr/share/roninhub/removable-apps: listed in Library, may be removed
    QString debPackage(const QString &id) const;   // a Library .deb row's package
    QList<Pending> m_queue;
    QString m_running;
    QPointer<Job> m_runningJob;
    bool m_runningCancellable = false;
    QString m_runningPage;
    bool m_doneCancelled = false;
    bool m_runningFlatpak = false;
    bool m_cancelled = false;   // the person stopped the one running
    int m_stallMs = 15 * 60 * 1000;
    // from an install being cancelled to clearing what it left, and to the last time that is done
    int m_sweepMs = 20 * 1000, m_sweepAgainMs = 10 * 60 * 1000;
    qint64 m_sweepSince = 0;   // when it was cancelled; 0: nothing to clear
    QString m_sweepFile;
    QTimer *m_sweepTimer = nullptr;
    void leaveSweep(qint64 since);
    void waitToSweep(qint64 ms);
    void sweepIfDue();
    QHash<QString, QPair<QString, int>> m_jobs;  // key -> (status, percent)
};
