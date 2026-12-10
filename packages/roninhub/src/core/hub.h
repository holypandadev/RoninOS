#pragma once
#include <QFutureWatcher>
#include <QObject>
#include <QVariantMap>
#include <functional>

#include "applistmodel.h"
#include "backends.h"
#include "gpu.h"
#include "catalog.h"

class QTimer;

// What RoninHub's screens talk to: the catalogue, installed apps, updates, and one queue of jobs
// (one install, remove or update runs at a time; the rest wait).
class Hub : public QObject
{
    Q_OBJECT
    Q_PROPERTY(AppListModel *discover READ discover CONSTANT)
    Q_PROPERTY(AppListModel *featured READ featured CONSTANT)
    Q_PROPERTY(int revision READ revision NOTIFY revisionChanged)
    Q_PROPERTY(QString osName READ osName CONSTANT)
    Q_PROPERTY(qint64 freeSpace READ freeSpace NOTIFY installedChanged)
    Q_PROPERTY(AppListModel *searchResults READ searchResults CONSTANT)
    Q_PROPERTY(AppListModel *library READ library CONSTANT)
    Q_PROPERTY(AppListModel *updates READ updates CONSTANT)
    Q_PROPERTY(int updateCount READ updateCount NOTIFY updatesChanged)
    Q_PROPERTY(qint64 updateSize READ updateSize NOTIFY updatesChanged)
    Q_PROPERTY(bool restartNeeded READ restartNeeded NOTIFY updatesChanged)
    Q_PROPERTY(bool systemStaged READ systemStaged NOTIFY updatesChanged)
    Q_PROPERTY(QString updatesState READ updatesState NOTIFY updatesChanged)
    Q_PROPERTY(QString state READ state NOTIFY stateChanged)
    Q_PROPERTY(QString message READ message NOTIFY messageChanged)
    Q_PROPERTY(QString category READ category NOTIFY categoryChanged)
    Q_PROPERTY(QStringList categories READ categories CONSTANT)
    Q_PROPERTY(int installedApps READ installedApps NOTIFY installedChanged)
    Q_PROPERTY(int installedAddons READ installedAddons NOTIFY installedChanged)
    Q_PROPERTY(QVariantMap file READ file NOTIFY fileChanged)
    Q_PROPERTY(QStringList skippedSources READ skippedSources NOTIFY updatesChanged)
    Q_PROPERTY(QVariantList sources READ sources NOTIFY installedChanged)
    // The Drivers card: one map per graphics card (title, detail, state, recommended, status, percent).
    Q_PROPERTY(QVariantList drivers READ drivers NOTIFY revisionChanged)
public:
    using Loader = std::function<bool(Catalog &)>;
    // Takes ownership of the backends.
    Hub(IFlatpak *flatpak, IDebs *debs, Loader loader, QObject *parent = nullptr);
    ~Hub() override;

    AppListModel *discover() const { return m_discover; }
    AppListModel *featured() const { return m_featuredModel; }
    int revision() const { return m_revision; }  // changes whenever app() could answer differently
    QString osName() const;
    qint64 freeSpace() const;
    AppListModel *searchResults() const { return m_search; }
    AppListModel *library() const { return m_library; }
    AppListModel *updates() const { return m_updates; }
    int updateCount() const { return int(m_updates->rows().size()); }
    // Update rows in one group of the Updates page ("system", "apps", "drivers").
    Q_INVOKABLE int updateRowsIn(const QString &group) const;
    qint64 updateSize() const;
    bool restartNeeded() const { return m_systemUpgrades > 0; }
    bool systemStaged() const { return m_systemStaged; }
    QString updatesState() const { return m_updatesState; }
    QString state() const { return m_state; }
    QString message() const { return m_message; }
    QString category() const { return m_category; }
    QStringList categories() const;
    int installedApps() const;
    int installedAddons() const;
    const Catalog &catalog() const { return m_catalog; }
    void setFiles(IFiles *files);  // takes ownership
    void setMachine(IMachine *machine);  // takes ownership
    QVariantList drivers() const;
    Q_INVOKABLE void installDriver(int index);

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
    Q_INVOKABLE void remove(const QString &id, const QString &kind);
    Q_INVOKABLE bool open(const QString &id, const QString &kind);
    Q_INVOKABLE void checkUpdates();
    Q_INVOKABLE void updateAll();
    Q_INVOKABLE void refreshUpdateList();  // in the background; updatesRefreshed() when done
    // Lets background work started here (the update check, reading a file) end, with the event
    // loop running; call before the program exits.
    // At most `ms`, then the network checks are told to stop.
    void settle(int ms = 120000);
    bool busy() const { return !m_running.isEmpty() || !m_queue.isEmpty(); }
    Q_INVOKABLE QString jobStatus(const QString &id) const;
    Q_INVOKABLE int jobPercent(const QString &id) const;
    Q_INVOKABLE void clearMessage();

signals:
    void jobChanged(const QString &id, int percent, const QString &phase, const QString &status);
    void jobFinished(const QString &id, bool ok, const QString &message);
    void updatesChanged();
    void stateChanged();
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
    };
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
    };
    void applyUpdates(const UpdateLists &lists);
    QFutureWatcher<UpdateLists> *m_updatesWatcher = nullptr;
    bool m_refreshAgain = false;
    AppListModel::Row rowFor(const AppEntry &e) const;

    bool launchDesktopFile(const QString &file) const;
    IFiles *m_files = nullptr;
    IMachine *m_machine = nullptr;
    QList<Gpu> m_gpus;          // read once per load()
    bool m_secureBoot = false;
    QSet<QString> m_driverPackages;  // RoninOS driver packages installed
    FileInfo m_fileInfo;
    QString m_fileState;  // "", "checking", "ready", "error"
    bool m_fileInstalled = false;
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
    AppListModel *m_discover, *m_featuredModel, *m_search, *m_library, *m_updates;
    int m_revision = 0;
    void bump();
    QList<InstalledFlatpak> m_installedFlatpaks;
    QHash<QString, QString> m_installedDebs;  // store apps only
    QList<UpgradeInfo> m_upgrades;
    int m_systemUpgrades = 0;
    bool m_systemStaged = false;
    QString m_updatesState;  // "", "checking", "updating", "done"
    QString m_state = QStringLiteral("loading");
    int m_catalogTimeout = 45000;
    bool m_catalogRefreshing = false;
    QTimer *m_catalogDeadline = nullptr;
    QString m_message, m_category, m_searchText;
    QStringList m_featured;
    QList<Pending> m_queue;
    QString m_running;
    QHash<QString, QPair<QString, int>> m_jobs;  // key -> (status, percent)
};
