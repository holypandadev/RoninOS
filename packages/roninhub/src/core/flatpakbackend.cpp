#include "flatpakbackend.h"
#include "appsdisks.h"
#include "boundedrun.h"
#include "desktopentries.h"
#include "localfile.h"
#include "storetext.h"
#include <QCoreApplication>
#include <QProcess>
#include <cstdio>
#include <QEventLoop>
#include <QNetworkReply>
#include <QNetworkAccessManager>
#include <QPointer>
#include <memory>
#include <vector>

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QSet>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QThread>
#include <QUrl>
#include <QXmlStreamReader>
#include <QtGlobal>

#pragma push_macro("signals")
#undef signals
#include <flatpak.h>
#pragma pop_macro("signals")

struct FlatpakBackend::Private {
    QString path;      // empty: the system installation
    QString userPath;  // empty: the user's installation in ~/.local/share/flatpak
};

namespace {

using InstallationPtr = std::unique_ptr<FlatpakInstallation, decltype(&g_object_unref)>;

InstallationPtr openInstallation(const QString &path, GError **error)
{
    FlatpakInstallation *inst = nullptr;
    if (path.isEmpty()) {
        inst = flatpak_installation_new_system(nullptr, error);
    } else {
        g_autoptr(GFile) file = g_file_new_for_path(path.toUtf8().constData());
        inst = flatpak_installation_new_for_path(file, TRUE, nullptr, error);
    }
    return InstallationPtr(inst, g_object_unref);
}

InstallationPtr openUserInstallation(const QString &path, GError **error)
{
    FlatpakInstallation *inst = nullptr;
    if (path.isEmpty()) {
        inst = flatpak_installation_new_user(nullptr, error);
    } else {
        g_autoptr(GFile) file = g_file_new_for_path(path.toUtf8().constData());
        inst = flatpak_installation_new_for_path(file, TRUE, nullptr, error);
    }
    return InstallationPtr(inst, g_object_unref);
}

// Which installation a transaction works on.
struct Where {
    QString path;
    bool user = false;
    QString systemPath;  // the user installation also uses the system's runtimes
    // A system installation by its name: another disk's. It takes no runtimes from the main disk:
    // `flatpak uninstall --unused` there removes one only this disk's apps use (Flatpak 1.16.6).
    QString id;
};

InstallationPtr openWhere(const Where &w, GError **error)
{
    if (!w.id.isEmpty())
        return InstallationPtr(flatpak_installation_new_system_with_id(w.id.toUtf8().constData(), nullptr, error), g_object_unref);
    return w.user ? openUserInstallation(w.path, error) : openInstallation(w.path, error);
}

// RoninHub itself, for what it does in a process of its own (runFlatpakDiskWorker).
QString workerProgram() { return qEnvironmentVariable("RONINHUB_PROGRAM", QCoreApplication::applicationFilePath()); }

QString str(const char *s) { return s ? QString::fromUtf8(s) : QString(); }

bool looksLikeNetwork(const GError *error)
{
    if (!error)
        return false;
    const QString m = str(error->message);
    for (const char *hint : {"connect", "resolve", "network", "timed out", "Timeout", "While fetching", "While pulling", "Server returned", "curl", "Connection"})
        if (m.contains(QLatin1String(hint), Qt::CaseInsensitive))
            return true;
    // Offline, Flatpak cannot read the remote's summary and reports the ref as missing, while the
    // catalogue (downloaded earlier) still lists the app: for the user that is a download problem.
    return error->domain == G_RESOLVER_ERROR || g_error_matches(error, FLATPAK_ERROR, FLATPAK_ERROR_REF_NOT_FOUND);
}

bool looksLikeNoSpace(const QString &m)
{
    return m.contains(QLatin1String("min-free-space"), Qt::CaseInsensitive)
        || m.contains(QLatin1String("No space left"), Qt::CaseInsensitive);
}

InstalledFlatpak toInstalled(FlatpakInstalledRef *r)
{
    InstalledFlatpak out;
    g_autofree char *ref = flatpak_ref_format_ref(FLATPAK_REF(r));
    out.ref = str(ref);
    out.id = str(flatpak_ref_get_name(FLATPAK_REF(r)));
    out.remote = str(flatpak_installed_ref_get_origin(r));
    out.version = str(flatpak_installed_ref_get_appdata_version(r));
    out.name = str(flatpak_installed_ref_get_appdata_name(r)).simplified();
    out.icon = iconFile(out.id, {str(flatpak_installed_ref_get_deploy_dir(r)) + QStringLiteral("/export/share")});
    return out;
}

struct TransactionContext {
    Job *job;
    int operations = 1;
    int done = 0;
};

void onProgressChanged(FlatpakTransactionProgress *progress, gpointer data)
{
    auto *ctx = static_cast<TransactionContext *>(data);
    const int per = 100 / qMax(1, ctx->operations);
    const int pct = ctx->done * per + flatpak_transaction_progress_get_progress(progress) * per / 100;
    ctx->job->reportProgress(pct, QStringLiteral("Downloading"));
}

void onNewOperation(FlatpakTransaction *, FlatpakTransactionOperation *, FlatpakTransactionProgress *progress, gpointer data)
{
    flatpak_transaction_progress_set_update_frequency(progress, 250);
    g_signal_connect(progress, "changed", G_CALLBACK(onProgressChanged), data);
}

void onOperationDone(FlatpakTransaction *, FlatpakTransactionOperation *, const char *, FlatpakTransactionResult, gpointer data)
{
    auto *ctx = static_cast<TransactionContext *>(data);
    ++ctx->done;
}

// Taking an app away takes its add-ons too, and then Flatpak looks for them again: what is already gone is no
// failure, and the rest goes on.
gboolean onOperationError(FlatpakTransaction *, FlatpakTransactionOperation *op, const GError *error, FlatpakTransactionErrorDetails, gpointer)
{
    return flatpak_transaction_operation_get_operation_type(op) == FLATPAK_TRANSACTION_OPERATION_UNINSTALL
        && g_error_matches(error, FLATPAK_ERROR, FLATPAK_ERROR_NOT_INSTALLED);
}

gboolean onReady(FlatpakTransaction *transaction, gpointer data)
{
    auto *ctx = static_cast<TransactionContext *>(data);
    GList *ops = flatpak_transaction_get_operations(transaction);
    ctx->operations = qMax(1, int(g_list_length(ops)));
    g_list_free_full(ops, g_object_unref);
    return TRUE;
}

// Runs fn(installation, transaction) on a worker thread and finishes the job with its result.
gboolean onAddNewRemote(FlatpakTransaction *, FlatpakTransactionRemoteReason, const char *, const char *, const char *, gpointer)
{
    return TRUE;  // only ever reached for the user's own installation: its runtime's source, for this user alone
}

template<typename AddOps>
// fromFile: the install comes from a bundle or a .flatpakref. libflatpak only turns those into
// operations when the transaction runs, so until then the transaction looks empty.
Job *runTransaction(QObject *parent, const Where &where, AddOps addOps, std::function<QString(const GError *)> describe, bool fromFile = false)
{
    auto *job = new Job(parent);
    // its thread's and its Cancel's: the person can press it after the thread is done, before the window hears of it
    const std::shared_ptr<GCancellable> kept(g_cancellable_new(), [](GCancellable *c) { g_object_unref(c); });
    job->setCancelHandler([kept] { g_cancellable_cancel(kept.get()); });
    QThread *thread = QThread::create([job, where, addOps, describe, kept, fromFile] {
        GCancellable *cancellable = kept.get();
        g_autoptr(GError) error = nullptr;
        auto inst = openWhere(where, &error);
        if (!inst) {
            qWarning("flatpak: %s", error ? error->message : "no installation");
            job->finish(false, describe(error));
            return;
        }
        g_autoptr(FlatpakTransaction) tx = flatpak_transaction_new_for_installation(inst.get(), cancellable, &error);
        bool ok = tx != nullptr;
        TransactionContext ctx{job};
        if (ok) {
            flatpak_transaction_set_no_interaction(tx, TRUE);
            // an add-on is a runtime to Flatpak, which would keep it for good once asked for by name: it goes
            // when no app uses it any more, like the rest
            flatpak_transaction_set_disable_auto_pin(tx, TRUE);
            g_signal_connect(tx, "new-operation", G_CALLBACK(onNewOperation), &ctx);
            g_signal_connect(tx, "operation-done", G_CALLBACK(onOperationDone), &ctx);
            g_signal_connect(tx, "ready", G_CALLBACK(onReady), &ctx);
            g_signal_connect(tx, "operation-error", G_CALLBACK(onOperationError), &ctx);
            if (where.user) {
                g_signal_connect(tx, "add-new-remote", G_CALLBACK(onAddNewRemote), &ctx);
                g_autoptr(GError) ignored = nullptr;
                auto system = openInstallation(where.systemPath, &ignored);
                if (system)
                    flatpak_transaction_add_dependency_source(tx, system.get());
            }
            ok = addOps(inst.get(), tx, &error);
        }
        if (ok && (fromFile || !flatpak_transaction_is_empty(tx)))
            ok = flatpak_transaction_run(tx, cancellable, &error);
        if (!ok)
            qWarning("flatpak: %s", error ? error->message : "failed");
        job->finish(ok, ok ? QString() : describe(error));
    });
    QObject::connect(thread, &QThread::finished, thread, &QObject::deleteLater);
    thread->start();
    return job;
}

} // namespace

namespace {
Job *updateAllIn(QObject *parent, const Where &where);
}

QString flatpakArch() { return QString::fromUtf8(flatpak_get_default_arch()); }

FlatpakBackend::FlatpakBackend(QObject *parent)
    : QObject(parent), d(new Private)
{
    d->path = qEnvironmentVariable("RONINHUB_FLATPAK_INSTALLATION");
    d->userPath = qEnvironmentVariable("RONINHUB_FLATPAK_USER_INSTALLATION");
}

FlatpakBackend::~FlatpakBackend() { delete d; }

QString FlatpakBackend::installationPath() const
{
    if (!d->path.isEmpty())
        return d->path;
    g_autoptr(GError) error = nullptr;
    auto inst = openInstallation({}, &error);
    if (!inst)
        return QStringLiteral("/var/lib/flatpak");
    g_autoptr(GFile) file = flatpak_installation_get_path(inst.get());
    g_autofree char *p = g_file_get_path(file);
    return str(p);
}

namespace {
// Reading an installation that isn't in this process's list yet works by its path.
InstallationPtr openDiskToRead(const AppsDisk &disk, GError **error)
{
    g_autoptr(GFile) file = g_file_new_for_path(QFile::encodeName(disk.path).constData());
    return InstallationPtr(flatpak_installation_new_for_path(file, FALSE, nullptr, error), g_object_unref);
}

QString diskMemory(const AppsDisk &disk)
{
    return QStandardPaths::writableLocation(QStandardPaths::GenericStateLocation) + QStringLiteral("/roninhub/disk-apps/") + disk.uuid;
}

// The apps of a disk that isn't connected, as they were when it last was.
QList<InstalledFlatpak> rememberedApps(const AppsDisk &disk)
{
    QList<InstalledFlatpak> out;
    QFile f(diskMemory(disk));
    if (f.open(QIODevice::ReadOnly))
        for (const QString &line : QString::fromUtf8(f.read(1 << 20)).split(QLatin1Char('\n'), Qt::SkipEmptyParts)) {
            InstalledFlatpak a;
            a.ref = line.section(QLatin1Char('\t'), 0, 0);
            a.version = line.section(QLatin1Char('\t'), 1);
            a.id = a.ref.section(QLatin1Char('/'), 1, 1);
            a.available = false;
            out << a;
        }
    return out;
}

void rememberApps(const AppsDisk &disk, const QList<InstalledFlatpak> &apps)
{
    QByteArray text;
    for (const auto &a : apps)
        if (a.disk == disk.id)
            text += (a.ref + QLatin1Char('\t') + a.version + QLatin1Char('\n')).toUtf8();
    const QString file = diskMemory(disk);
    QFile f(file);
    if (f.open(QIODevice::ReadOnly) && f.readAll() == text)
        return;
    f.close();
    QDir().mkpath(QFileInfo(file).path());
    if (f.open(QIODevice::WriteOnly | QIODevice::Truncate))
        f.write(text);
}
} // namespace

QList<InstalledFlatpak> FlatpakBackend::installedApps() const
{
    QList<InstalledFlatpak> out;
    QSet<QString> seen;
    const auto read = [&](FlatpakInstallation *inst, bool user, const AppsDisk *disk) {
        g_autoptr(GError) error = nullptr;
        g_autoptr(GPtrArray) refs = flatpak_installation_list_installed_refs_by_kind(inst, FLATPAK_REF_KIND_APP, nullptr, &error);
        for (guint i = 0; refs && i < refs->len; ++i) {
            InstalledFlatpak f = toInstalled(FLATPAK_INSTALLED_REF(g_ptr_array_index(refs, i)));
            f.user = user;
            if (disk) {
                f.disk = disk->id;
                f.diskName = disk->name;
            }
            // A bundle that didn't say where it comes from gets a remote with no URL: nothing updates it.
            g_autoptr(FlatpakRemote) remote = flatpak_installation_get_remote_by_name(inst, f.remote.toUtf8().constData(), nullptr, nullptr);
            g_autofree char *url = remote ? flatpak_remote_get_url(remote) : nullptr;
            f.updatable = url && *url;
            if (!seen.contains(f.ref)) {  // the main disk's copy wins, then another disk's
                seen.insert(f.ref);
                out << f;
            }
        }
    };
    g_autoptr(GError) error = nullptr;
    if (auto inst = openInstallation(d->path, &error))
        read(inst.get(), false, nullptr);
    const QList<AppsDisk> disks = appsDisks();
    for (const AppsDisk &disk : disks) {
        if (disk.ready()) {
            g_autoptr(GError) diskError = nullptr;
            if (auto inst = openDiskToRead(disk, &diskError)) {
                read(inst.get(), false, &disk);
                rememberApps(disk, out);
            } else {
                qWarning("flatpak: %s: %s", qPrintable(disk.path), diskError ? diskError->message : "cannot read");
            }
        }
    }
    g_autoptr(GError) userError = nullptr;
    if (auto inst = openUserInstallation(d->userPath, &userError))
        read(inst.get(), true, nullptr);
    for (const AppsDisk &disk : disks)
        if (!disk.ready())
            for (InstalledFlatpak a : rememberedApps(disk))
                if (!seen.contains(a.ref)) {
                    seen.insert(a.ref);
                    a.disk = disk.id;
                    a.diskName = disk.name;
                    out << a;
                }
    shareDiskLaunchers(QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation));
    return out;
}

namespace {
QByteArray bytesOf(GBytes *bytes)
{
    gsize size = 0;
    const auto *data = bytes ? static_cast<const char *>(g_bytes_get_data(bytes, &size)) : nullptr;
    return QByteArray(data, qsizetype(size));
}

QByteArray metadataOf(FlatpakInstalledRef *ref)
{
    g_autoptr(GBytes) bytes = ref ? flatpak_installed_ref_load_metadata(ref, nullptr, nullptr) : nullptr;
    return bytesOf(bytes);
}

// The app or platform as its remote has it, from the list that remote left on this PC; mayAsk: from the
// remote itself when there is no list yet.
FlatpakRemoteRef *remoteRef(FlatpakInstallation *inst, const QString &remote, FlatpakRef *r, bool mayAsk)
{
    const auto fetch = [&](FlatpakQueryFlags flags) {
        return flatpak_installation_fetch_remote_ref_sync_full(inst, remote.toUtf8().constData(), flatpak_ref_get_kind(r), flatpak_ref_get_name(r),
                                                               flatpak_ref_get_arch(r), flatpak_ref_get_branch(r), flags, nullptr, nullptr);
    };
    FlatpakRemoteRef *found = fetch(FLATPAK_QUERY_FLAGS_ONLY_CACHED);
    return found || !mayAsk ? found : fetch(FLATPAK_QUERY_FLAGS_NONE);
}

// What the newer version of an installed app can do and this one can't.
QStringList asksFor(FlatpakInstallation *inst, FlatpakInstalledRef *r)
{
    g_autoptr(FlatpakRemoteRef) newer = remoteRef(inst, str(flatpak_installed_ref_get_origin(r)), FLATPAK_REF(r), false);
    const QByteArray before = metadataOf(r), after = newer ? bytesOf(flatpak_remote_ref_get_metadata(newer)) : QByteArray();
    return before.isEmpty() || after.isEmpty() ? QStringList{} : newPermissions(plainPermissions(before), plainPermissions(after));
}
} // namespace

namespace {
// Installed apps whose source (a remote with a URL) has a newer commit than the one installed.
GPtrArray *userAppsWithNewCommits(FlatpakInstallation *inst)
{
    GPtrArray *out = g_ptr_array_new_with_free_func(g_object_unref);
    g_autoptr(GError) error = nullptr;
    g_autoptr(GPtrArray) installed = flatpak_installation_list_installed_refs_by_kind(inst, FLATPAK_REF_KIND_APP, nullptr, &error);
    for (guint i = 0; installed && i < installed->len; ++i) {
        auto *r = FLATPAK_INSTALLED_REF(g_ptr_array_index(installed, i));
        const char *origin = flatpak_installed_ref_get_origin(r);
        g_autoptr(FlatpakRemote) remote = origin ? flatpak_installation_get_remote_by_name(inst, origin, nullptr, nullptr) : nullptr;
        g_autofree char *url = remote ? flatpak_remote_get_url(remote) : nullptr;
        if (!url || !*url)
            continue;  // nowhere to update from
        g_autoptr(GError) fetchError = nullptr;
        g_autoptr(FlatpakRemoteRef) newest = flatpak_installation_fetch_remote_ref_sync(
            inst, origin, FLATPAK_REF_KIND_APP, flatpak_ref_get_name(FLATPAK_REF(r)), flatpak_ref_get_arch(FLATPAK_REF(r)),
            flatpak_ref_get_branch(FLATPAK_REF(r)), nullptr, &fetchError);
        if (!newest) {
            qWarning("flatpak: %s", fetchError ? fetchError->message : "cannot read the source");
            continue;
        }
        const char *have = flatpak_installed_ref_get_latest_commit(r);
        if (!have)
            have = flatpak_ref_get_commit(FLATPAK_REF(r));
        const char *latest = flatpak_ref_get_commit(FLATPAK_REF(newest));
        if (latest && have && g_strcmp0(latest, have) != 0)
            g_ptr_array_add(out, g_object_ref(r));
    }
    return out;
}
} // namespace

QList<InstalledFlatpak> FlatpakBackend::updates() const
{
    QList<InstalledFlatpak> out;
    for (const bool user : {false, true}) {
        g_autoptr(GError) error = nullptr;
        auto inst = user ? openUserInstallation(d->userPath, &error) : openInstallation(d->path, &error);
        if (!inst)
            continue;
        g_autoptr(GPtrArray) refs = flatpak_installation_list_installed_refs_for_update(inst.get(), nullptr, &error);
        if (!refs && user) {
            // The user's apps run on runtimes from the system installation, which this call can't
            // see, so it fails as a whole. Compare each app with its source's newest commit instead.
            qWarning("flatpak: %s; checking the user's apps one by one", error ? error->message : "cannot list updates");
            refs = userAppsWithNewCommits(inst.get());
        }
        if (!refs) {
            qWarning("flatpak: %s", error ? error->message : "cannot list updates");
            continue;
        }
        for (guint i = 0; i < refs->len; ++i) {
            auto *r = FLATPAK_INSTALLED_REF(g_ptr_array_index(refs, i));
            if (flatpak_ref_get_kind(FLATPAK_REF(r)) == FLATPAK_REF_KIND_APP) {
                InstalledFlatpak f = toInstalled(r);
                f.user = user;
                f.asks = asksFor(inst.get(), r);
                out << f;
            }
        }
    }
    for (const AppsDisk &disk : appsDisks()) {
        if (!disk.ready())
            continue;
        int code = -1;
        const QByteArray lines = boundedRun(workerProgram(), {QStringLiteral("--flatpak-disk"), QStringLiteral("updates"), disk.id}, 300000, 8 << 20, &code);
        if (code != 0)
            qWarning("flatpak: cannot list the updates on %s", qPrintable(disk.name));
        for (const QString &line : QString::fromUtf8(lines).split(QLatin1Char('\n'))) {
            const QStringList w = line.split(QLatin1Char('\t'));
            if (w.size() < 4 || w.at(0) != QLatin1String("U"))
                continue;
            InstalledFlatpak f;
            f.ref = w.at(1);
            f.id = f.ref.section(QLatin1Char('/'), 1, 1);
            f.remote = w.at(2);
            f.version = w.at(3);
            f.asks = w.mid(4);
            f.disk = disk.id;
            f.diskName = disk.name;
            out << f;
        }
    }
    return out;
}

namespace {
Job *installIn(QObject *parent, const Where &where, const QString &ref, const QString &remote, const QString &name)
{
    const QByteArray r = ref.toUtf8();
    const QByteArray wanted = remote.toUtf8();
    return runTransaction(parent, where, [r, wanted](FlatpakInstallation *inst, FlatpakTransaction *tx, GError **error) -> gboolean {
        // The catalogue's remote name, or the first enabled remote when that one is gone.
        QByteArray use = wanted;
        g_autoptr(FlatpakRemote) named = use.isEmpty() ? nullptr : flatpak_installation_get_remote_by_name(inst, use.constData(), nullptr, nullptr);
        if (!named) {
            g_autoptr(GPtrArray) remotes = flatpak_installation_list_remotes(inst, nullptr, error);
            if (!remotes)
                return FALSE;
            use.clear();
            for (guint i = 0; i < remotes->len && use.isEmpty(); ++i) {
                auto *rem = FLATPAK_REMOTE(g_ptr_array_index(remotes, i));
                if (!flatpak_remote_get_disabled(rem))
                    use = flatpak_remote_get_name(rem);
            }
        }
        return flatpak_transaction_add_install(tx, use.constData(), r.constData(), nullptr, error);
    }, [name](const GError *e) {
        if (e && looksLikeNoSpace(str(e->message)))
            return QStringLiteral("There isn't enough free space to install %1.").arg(name);
        return looksLikeNetwork(e) ? QStringLiteral("Couldn't download %1. Check your internet connection.").arg(name)
                                   : QStringLiteral("Couldn't install %1. Try again later.").arg(name);
    });
}

} // namespace

Job *FlatpakBackend::install(const QString &ref, const QString &remote, const QString &name, const QString &disk)
{
    if (!disk.isEmpty())
        return onDisk({QStringLiteral("install"), disk, ref, remote, name}, QStringLiteral("Couldn't install %1. Try again later.").arg(name));
    return installIn(this, Where{d->path}, ref, remote, name);
}

AppsTarget FlatpakBackend::appsTarget() const
{
    const QString uuid = chosenAppsDisk();
    if (uuid.isEmpty())
        return {};
    for (const AppsDisk &a : appsDisks())
        if (a.uuid == uuid)
            return {a.id, a.name, a.ready()};
    return {appsDiskId(uuid), QStringLiteral("the disk chosen in Settings"), false};
}

// Follows a worker (runFlatpakDiskWorker) to its end.
Job *FlatpakBackend::onDisk(const QStringList &args, const QString &failure)
{
    auto *job = new Job(this);
    auto *p = new QProcess(job);
    p->setProcessChannelMode(QProcess::ForwardedErrorChannel);
    job->setCancelHandler([p = QPointer<QProcess>(p)] { if (p) p->terminate(); });
    connect(p, &QProcess::readyReadStandardOutput, job, [job, p] {
        while (p->canReadLine()) {
            const QString line = QString::fromUtf8(p->readLine()).chopped(1);
            if (line.startsWith(QLatin1String("P\t")))
                job->reportProgress(line.section(QLatin1Char('\t'), 1, 1).toInt(), line.section(QLatin1Char('\t'), 2));
            else if (line.startsWith(QLatin1String("F\t")))
                job->setProperty("failure", line.mid(2));
        }
    });
    connect(p, &QProcess::finished, job, [job, failure](int code, QProcess::ExitStatus status) {
        const bool ok = status == QProcess::NormalExit && code == 0;
        const QString said = job->property("failure").toString();
        job->finish(ok, ok ? QString() : said.isEmpty() ? failure : said);
    });
    connect(p, &QProcess::errorOccurred, job, [job, failure](QProcess::ProcessError e) {
        if (e == QProcess::FailedToStart)
            job->finish(false, failure);
    });
    p->start(workerProgram(), QStringList{QStringLiteral("--flatpak-disk")} + args);
    return job;
}

namespace {
Job *removeIn(QObject *parent, const Where &where, const QString &ref, const QString &name)
{
    const QByteArray r = ref.toUtf8();
    return runTransaction(parent, where, [r](FlatpakInstallation *, FlatpakTransaction *tx, GError **error) -> gboolean {
        return flatpak_transaction_add_uninstall(tx, r.constData(), error);
    }, [name](const GError *) { return QStringLiteral("Couldn't remove %1. Try again later.").arg(name); });
}

Job *updateIn(QObject *parent, const Where &where, const QString &ref)
{
    const QByteArray r = ref.toUtf8();
    return runTransaction(parent, where, [r](FlatpakInstallation *, FlatpakTransaction *tx, GError **error) -> gboolean {
        return flatpak_transaction_add_update(tx, r.constData(), nullptr, nullptr, error);
    }, [](const GError *e) {
        return looksLikeNetwork(e) ? QStringLiteral("Couldn't download the app update. Check your internet connection.")
                                   : QStringLiteral("Couldn't update the app. Try again later.");
    });
}

// What `flatpak uninstall --unused` removes there.
Job *removeUnusedIn(QObject *parent, const Where &where)
{
    return runTransaction(parent, where, [](FlatpakInstallation *inst, FlatpakTransaction *tx, GError **error) -> gboolean {
        g_autoptr(GPtrArray) refs = flatpak_installation_list_unused_refs(inst, nullptr, nullptr, error);
        if (!refs)
            return FALSE;
        for (guint i = 0; i < refs->len; ++i) {
            g_autofree char *ref = flatpak_ref_format_ref(FLATPAK_REF(g_ptr_array_index(refs, i)));
            if (!flatpak_transaction_add_uninstall(tx, ref, error))
                return FALSE;
        }
        return TRUE;
    }, [](const GError *) { return QStringLiteral("Couldn't free the space the removed app used. Try again later."); });
}

// Runs the jobs one after another, all of them, as one: it fails with the first failure's message.
struct Chain {
    QList<std::function<Job *()>> steps;
    qsizetype at = 0;
    bool ok = true;
    QString message;
};
void nextInChain(Job *all, const std::shared_ptr<Chain> &c)
{
    if (c->at == c->steps.size()) {
        all->finish(c->ok, c->message);
        return;
    }
    const int from = int(100 * c->at / c->steps.size()), count = int(c->steps.size());
    Job *step = c->steps.at(c->at++)();
    QObject::connect(step, &Job::progress, all, [all, from, count](int pct, const QString &phase) { all->reportProgress(from + pct / count, phase); });
    const auto ended = [all, c, step](bool ok, const QString &message) {
        step->deleteLater();
        if (!ok && c->ok) {
            c->ok = false;
            c->message = message;
        }
        nextInChain(all, c);
    };
    if (step->isFinished())
        ended(step->ok(), step->message());
    else
        QObject::connect(step, &Job::finished, all, ended);
}
Job *inTurn(QObject *parent, const QList<std::function<Job *()>> &steps)
{
    auto *all = new Job(parent);
    nextInChain(all, std::make_shared<Chain>(Chain{steps, 0, true, {}}));
    return all;
}
} // namespace

Job *FlatpakBackend::remove(const QString &ref, const QString &name)
{
    // The installation that holds it: the system's, else another disk's, else the user's own.
    g_autoptr(FlatpakRef) parsed = flatpak_ref_parse(ref.toUtf8().constData(), nullptr);
    const auto holds = [&parsed](FlatpakInstallation *inst) {
        g_autoptr(FlatpakInstalledRef) there =
            inst && parsed ? flatpak_installation_get_installed_ref(inst, flatpak_ref_get_kind(parsed), flatpak_ref_get_name(parsed),
                                                                    flatpak_ref_get_arch(parsed), flatpak_ref_get_branch(parsed), nullptr, nullptr)
                           : nullptr;
        return there != nullptr;
    };
    g_autoptr(GError) error = nullptr;
    if (holds(openInstallation(d->path, &error).get()))
        return removeIn(this, Where{d->path}, ref, name);
    for (const AppsDisk &disk : appsDisks()) {
        g_autoptr(GError) diskError = nullptr;
        if (disk.ready() && holds(openDiskToRead(disk, &diskError).get()))
            return onDisk({QStringLiteral("remove"), disk.id, ref, name}, QStringLiteral("Couldn't remove %1. Try again later.").arg(name));
    }
    return removeIn(this, Where{d->userPath, true, d->path}, ref, name);
}

namespace {
// What `flatpak override --user --env` writes.
QString overridesFile(const QString &userPath, const QString &appId)
{
    static const QRegularExpression okId(QStringLiteral("\\A[A-Za-z0-9_-]+(\\.[A-Za-z0-9_-]+)+\\z"));
    auto user = openUserInstallation(userPath, nullptr);
    if (!user || !okId.match(appId).hasMatch())
        return {};
    g_autoptr(GFile) dir = flatpak_installation_get_path(user.get());
    g_autofree char *path = g_file_get_path(dir);
    return str(path) + QStringLiteral("/overrides/") + appId;
}
} // namespace

QString FlatpakBackend::appVariable(const QString &appId, const QString &name) const
{
    g_autoptr(GKeyFile) keys = g_key_file_new();
    if (!g_key_file_load_from_file(keys, overridesFile(d->userPath, appId).toUtf8().constData(), G_KEY_FILE_NONE, nullptr))
        return {};
    g_autofree char *value = g_key_file_get_string(keys, "Environment", name.toUtf8().constData(), nullptr);
    return str(value);
}

void FlatpakBackend::setAppVariable(const QString &appId, const QString &name, const QString &value)
{
    const QString file = overridesFile(d->userPath, appId);
    g_autoptr(GKeyFile) keys = g_key_file_new();
    // a file there that can't be read is the person's: left as it is
    if (file.isEmpty() || (!g_key_file_load_from_file(keys, file.toUtf8().constData(), G_KEY_FILE_KEEP_COMMENTS, nullptr) && QFile::exists(file)))
        return;
    if (value.isEmpty()) {
        g_key_file_remove_key(keys, "Environment", name.toUtf8().constData(), nullptr);
        gsize left = 0;
        g_auto(GStrv) rest = g_key_file_get_keys(keys, "Environment", &left, nullptr);
        if (left == 0)
            g_key_file_remove_group(keys, "Environment", nullptr);
    } else {
        g_key_file_set_string(keys, "Environment", name.toUtf8().constData(), value.toUtf8().constData());
    }
    gsize groups = 0;
    g_auto(GStrv) names = g_key_file_get_groups(keys, &groups);
    if (groups == 0) {
        QFile::remove(file);
        return;
    }
    QDir().mkpath(QFileInfo(file).path());
    g_key_file_save_to_file(keys, file.toUtf8().constData(), nullptr);
}

QList<FlatpakAddon> FlatpakBackend::addons(const InstalledFlatpak &app, bool games) const
{
    std::vector<InstallationPtr> places;   // an app finds its add-ons in any of them
    g_autoptr(GError) error = nullptr;
    if (auto system = openInstallation(d->path, &error))
        places.push_back(std::move(system));
    for (const AppsDisk &disk : appsDisks())
        if (disk.ready())
            if (auto inst = openDiskToRead(disk, nullptr))
                places.push_back(std::move(inst));
    if (auto user = openUserInstallation(d->userPath, nullptr))
        places.push_back(std::move(user));
    const auto metadata = [&places](const QString &ref) {
        g_autoptr(FlatpakRef) r = flatpak_ref_parse(ref.toUtf8().constData(), nullptr);
        for (const auto &inst : places) {
            g_autoptr(FlatpakInstalledRef) there = r ? flatpak_installation_get_installed_ref(inst.get(), flatpak_ref_get_kind(r), flatpak_ref_get_name(r),
                                                                                             flatpak_ref_get_arch(r), flatpak_ref_get_branch(r), nullptr, nullptr)
                                                     : nullptr;
            if (there)
                return metadataOf(there);
        }
        return QByteArray();
    };
    const QByteArray own = metadata(app.ref);
    if (own.isEmpty())
        return {};
    QList<AddonPoint> points = addonPoints(own, app.ref.section(QLatin1Char('/'), 3), false);
    g_autoptr(GKeyFile) keys = g_key_file_new();
    g_key_file_load_from_data(keys, own.constData(), gsize(own.size()), G_KEY_FILE_NONE, nullptr);
    g_autofree char *runtime = g_key_file_get_string(keys, "Application", "runtime", nullptr);
    if (const QString r = str(runtime); !r.isEmpty())
        points += addonPoints(metadata(QStringLiteral("runtime/") + r), r.section(QLatin1Char('/'), 2), true);

    QList<RuntimeRef> refs;
    const auto add = [&refs](FlatpakRef *r, const QString &remote, bool installed) {
        if (flatpak_ref_get_kind(r) == FLATPAK_REF_KIND_RUNTIME)
            refs << RuntimeRef{str(flatpak_ref_get_name(r)), str(flatpak_ref_get_arch(r)), str(flatpak_ref_get_branch(r)), remote, installed};
    };
    for (const auto &inst : places) {
        g_autoptr(GPtrArray) here = flatpak_installation_list_installed_refs_by_kind(inst.get(), FLATPAK_REF_KIND_RUNTIME, nullptr, nullptr);
        for (guint i = 0; here && i < here->len; ++i) {
            auto *r = FLATPAK_INSTALLED_REF(g_ptr_array_index(here, i));
            add(FLATPAK_REF(r), str(flatpak_installed_ref_get_origin(r)), true);
        }
    }
    // what can be added goes into the system's installation, from its sources; their lists were kept on this PC
    // when the catalogue was read, else they are asked for
    if (auto system = openInstallation(d->path, nullptr)) {
        g_autoptr(GPtrArray) remotes = flatpak_installation_list_remotes(system.get(), nullptr, nullptr);
        for (guint i = 0; remotes && i < remotes->len; ++i) {
            auto *remote = FLATPAK_REMOTE(g_ptr_array_index(remotes, i));
            if (flatpak_remote_get_disabled(remote) || flatpak_remote_get_noenumerate(remote))
                continue;
            const char *name = flatpak_remote_get_name(remote);
            g_autoptr(GPtrArray) list = flatpak_installation_list_remote_refs_sync_full(system.get(), name, FLATPAK_QUERY_FLAGS_ONLY_CACHED, nullptr, nullptr);
            if (!list)
                list = flatpak_installation_list_remote_refs_sync(system.get(), name, nullptr, nullptr);
            for (guint n = 0; list && n < list->len; ++n)
                add(FLATPAK_REF(g_ptr_array_index(list, n)), str(name), false);
        }
    }
    return matchAddons(points, refs, app.ref.section(QLatin1Char('/'), 2, 2), games || runsOtherPrograms(own));
}

StoreDetails FlatpakBackend::details(const QString &ref, const QString &remote) const
{
    StoreDetails out;
    g_autoptr(GError) error = nullptr;
    auto inst = openInstallation(d->path, &error);
    g_autoptr(FlatpakRef) app = flatpak_ref_parse(ref.toUtf8().constData(), nullptr);
    if (!inst || !app)
        return out;
    g_autoptr(FlatpakRemoteRef) there = remoteRef(inst.get(), remote, app, true);
    if (!there)
        return out;
    const QByteArray metadata = bytesOf(flatpak_remote_ref_get_metadata(there));
    out.known = !metadata.isEmpty();
    out.download = qint64(flatpak_remote_ref_get_download_size(there));
    out.permissions = plainPermissions(metadata);
    // the platform it runs on, when the disk it goes to hasn't got it: often more than the app itself
    g_autoptr(GKeyFile) keys = g_key_file_new();
    g_key_file_load_from_data(keys, metadata.constData(), gsize(metadata.size()), G_KEY_FILE_NONE, nullptr);
    g_autofree char *name = g_key_file_get_string(keys, "Application", "runtime", nullptr);
    g_autoptr(FlatpakRef) runtime = name ? flatpak_ref_parse((QByteArray("runtime/") + name).constData(), nullptr) : nullptr;
    InstallationPtr target(nullptr, g_object_unref);
    if (const AppsTarget to = appsTarget(); !to.disk.isEmpty())
        for (const AppsDisk &disk : appsDisks())
            if (disk.id == to.disk && disk.ready())
                target = openDiskToRead(disk, nullptr);
    g_autoptr(FlatpakInstalledRef) here =
        runtime ? flatpak_installation_get_installed_ref(target ? target.get() : inst.get(), FLATPAK_REF_KIND_RUNTIME, flatpak_ref_get_name(runtime),
                                                         flatpak_ref_get_arch(runtime), flatpak_ref_get_branch(runtime), nullptr, nullptr)
                : nullptr;
    if (runtime && !here) {
        g_autoptr(FlatpakRemoteRef) platform = remoteRef(inst.get(), remote, runtime, false);
        if (platform)
            out.download += qint64(flatpak_remote_ref_get_download_size(platform));
    }
    return out;
}

QList<EndOfLife> FlatpakBackend::endOfLife() const
{
    QList<EndOfLife> out;
    std::vector<InstallationPtr> places;
    if (auto system = openInstallation(d->path, nullptr))
        places.push_back(std::move(system));
    for (const AppsDisk &disk : appsDisks())
        if (disk.ready())
            if (auto inst = openDiskToRead(disk, nullptr))
                places.push_back(std::move(inst));
    if (auto user = openUserInstallation(d->userPath, nullptr))
        places.push_back(std::move(user));
    for (const auto &inst : places) {
        g_autoptr(GPtrArray) refs = flatpak_installation_list_installed_refs_by_kind(inst.get(), FLATPAK_REF_KIND_APP, nullptr, nullptr);
        for (guint i = 0; refs && i < refs->len; ++i) {
            auto *r = FLATPAK_INSTALLED_REF(g_ptr_array_index(refs, i));
            // its remote's word now, else what it said when this version was installed
            g_autoptr(FlatpakRemoteRef) there = remoteRef(inst.get(), str(flatpak_installed_ref_get_origin(r)), FLATPAK_REF(r), false);
            QString reason = str(there ? flatpak_remote_ref_get_eol(there) : nullptr), next = str(there ? flatpak_remote_ref_get_eol_rebase(there) : nullptr);
            if (reason.isEmpty() && next.isEmpty()) {
                reason = str(flatpak_installed_ref_get_eol(r));
                next = str(flatpak_installed_ref_get_eol_rebase(r));
            }
            if (!reason.isEmpty() || !next.isEmpty())
                out << EndOfLife{str(flatpak_ref_get_name(FLATPAK_REF(r))), reason, next.contains(QLatin1Char('/')) ? next.section(QLatin1Char('/'), 1, 1) : next};
        }
    }
    return out;
}

// In the system's installation, then the user's own, then the other disks'.
Job *FlatpakBackend::removeUnused()
{
    QList<std::function<Job *()>> steps{[this] { return removeUnusedIn(this, Where{d->path}); },
                                        [this] { return removeUnusedIn(this, Where{d->userPath, true, d->path}); }};
    for (const AppsDisk &disk : appsDisks())
        if (disk.ready())
            steps << [this, id = disk.id] {
                return onDisk({QStringLiteral("remove-unused"), id}, QStringLiteral("Couldn't free the space the removed app used. Try again later."));
            };
    return inTurn(this, steps);
}

// The system's apps, then the user's own, then the other disks'; one job for all.
Job *FlatpakBackend::updateAll()
{
    QList<std::function<Job *()>> steps{[this] { return updateAllIn(this, Where{d->path}); },
                                        [this] { return updateAllIn(this, Where{d->userPath, true, d->path}); }};
    for (const AppsDisk &disk : appsDisks())
        if (disk.ready())
            steps << [this, id = disk.id] { return onDisk({QStringLiteral("update-all"), id}, QStringLiteral("Couldn't update the apps. Try again later.")); };
    return inTurn(this, steps);
}

Job *FlatpakBackend::update(const QString &ref, bool user, const QString &disk)
{
    if (!disk.isEmpty())
        return onDisk({QStringLiteral("update"), disk, ref}, QStringLiteral("Couldn't update the app. Try again later."));
    return updateIn(this, user ? Where{d->userPath, true, d->path} : Where{d->path}, ref);
}

namespace {
Job *updateAllIn(QObject *parent, const Where &where)
{
    return runTransaction(parent, where, [user = where.user](FlatpakInstallation *inst, FlatpakTransaction *tx, GError **error) -> gboolean {
        g_autoptr(GPtrArray) refs = flatpak_installation_list_installed_refs_for_update(inst, nullptr, error);
        if (!refs && user) {
            // same as updates(): the runtimes are in the system installation
            g_clear_error(error);
            refs = userAppsWithNewCommits(inst);
        }
        if (!refs)
            return FALSE;
        for (guint i = 0; i < refs->len; ++i) {
            g_autofree char *ref = flatpak_ref_format_ref(FLATPAK_REF(g_ptr_array_index(refs, i)));
            if (!flatpak_transaction_add_update(tx, ref, nullptr, nullptr, error))
                return FALSE;
        }
        return TRUE;
    }, [](const GError *e) {
        return looksLikeNetwork(e) ? QStringLiteral("Couldn't download the app updates. Check your internet connection.")
                                   : QStringLiteral("Couldn't update the apps. Try again later.");
    });
}

} // namespace

Job *FlatpakBackend::refreshAppstream()
{
    auto *job = new Job(this);
    const QString path = d->path;
    QThread *thread = QThread::create([job, path] {
        g_autoptr(GError) error = nullptr;
        auto inst = openInstallation(path, &error);
        bool ok = inst != nullptr;
        if (ok) {
            g_autoptr(GPtrArray) remotes = flatpak_installation_list_remotes(inst.get(), nullptr, &error);
            ok = remotes != nullptr;
            for (guint i = 0; ok && i < remotes->len; ++i) {
                auto *rem = FLATPAK_REMOTE(g_ptr_array_index(remotes, i));
                if (flatpak_remote_get_disabled(rem))
                    continue;
                g_clear_error(&error);
                if (!flatpak_installation_update_appstream_full_sync(inst.get(), flatpak_remote_get_name(rem), nullptr, nullptr, nullptr,
                                                                     nullptr, nullptr, &error))
                    qWarning("flatpak: %s", error->message);  // one unreachable remote does not stop the others
            }
        }
        job->finish(ok, ok ? QString() : QStringLiteral("Can't load apps right now. Check your internet connection."));
    });
    QObject::connect(thread, &QThread::finished, thread, &QObject::deleteLater);
    thread->start();
    return job;
}

namespace {

QString downloadMessage(const GError *e, const QString &name)
{
    return looksLikeNetwork(e) ? QStringLiteral("Couldn't download %1. Check your internet connection.").arg(name)
                               : QStringLiteral("Couldn't install %1. Try again later.").arg(name);
}

QByteArray readFile(const QString &path, qint64 limit)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly) || f.size() > limit)
        return {};
    return f.readAll();
}

} // namespace

// The runtime a bundle's app needs, as "runtime/<id>/<arch>/<branch>", or empty.
static QByteArray bundleRuntime(const QByteArray &path)
{
    g_autoptr(GFile) file = g_file_new_for_path(path.constData());
    g_autoptr(GError) error = nullptr;
    g_autoptr(FlatpakBundleRef) bundle = flatpak_bundle_ref_new(file, &error);
    if (!bundle)
        return {};
    g_autoptr(GBytes) metadata = flatpak_bundle_ref_get_metadata(bundle);
    g_autoptr(GKeyFile) keys = g_key_file_new();
    gsize size = 0;
    const char *data = metadata ? static_cast<const char *>(g_bytes_get_data(metadata, &size)) : nullptr;
    if (!data || !g_key_file_load_from_data(keys, data, size, G_KEY_FILE_NONE, nullptr))
        return {};
    g_autofree char *runtime = g_key_file_get_string(keys, "Application", "runtime", nullptr);
    return runtime ? QByteArray("runtime/") + runtime : QByteArray();
}

// A bundle often doesn't say where its runtime comes from, and the user's own installation has
// no source to get it from. When neither installation has it, it comes from the system's
// sources (Flathub), as for a store app; then the app installs for the user.
Job *FlatpakBackend::installBundle(const QString &path, const QString &name)
{
    const QByteArray p = QFile::encodeName(path);
    const QByteArray runtime = bundleRuntime(p);
    const QString userPath = d->userPath;
    auto describe = [name](const GError *e) { return downloadMessage(e, name); };
    Job *needs = runTransaction(this, Where{d->path}, [runtime, userPath](FlatpakInstallation *inst, FlatpakTransaction *tx, GError **error) -> gboolean {
        g_autoptr(FlatpakRef) ref = runtime.isEmpty() ? nullptr : flatpak_ref_parse(runtime.constData(), nullptr);
        if (!ref)
            return TRUE;
        const auto kind = flatpak_ref_get_kind(ref);
        const char *id = flatpak_ref_get_name(ref), *arch = flatpak_ref_get_arch(ref), *branch = flatpak_ref_get_branch(ref);
        g_autoptr(FlatpakInstalledRef) inSystem = flatpak_installation_get_installed_ref(inst, kind, id, arch, branch, nullptr, nullptr);
        if (inSystem)
            return TRUE;
        auto user = openUserInstallation(userPath, nullptr);
        g_autoptr(FlatpakInstalledRef) inUser = user ? flatpak_installation_get_installed_ref(user.get(), kind, id, arch, branch, nullptr, nullptr) : nullptr;
        if (inUser)
            return TRUE;
        g_autoptr(GPtrArray) remotes = flatpak_installation_list_remotes(inst, nullptr, error);
        if (!remotes)
            return FALSE;
        for (guint i = 0; i < remotes->len; ++i) {
            auto *rem = FLATPAK_REMOTE(g_ptr_array_index(remotes, i));
            if (flatpak_remote_get_disabled(rem))
                continue;
            g_autoptr(FlatpakRemoteRef) found = flatpak_installation_fetch_remote_ref_sync(inst, flatpak_remote_get_name(rem), kind, id, arch, branch, nullptr, nullptr);
            if (found) {
                flatpak_transaction_set_disable_auto_pin(tx, TRUE);  // only for this app: it goes when the app goes
                return flatpak_transaction_add_install(tx, flatpak_remote_get_name(rem), runtime.constData(), nullptr, error);
            }
        }
        return TRUE;  // nowhere to get it: the bundle's own install says so
    }, describe);
    auto *all = new Job(this);
    auto current = std::make_shared<QPointer<Job>>(needs);
    all->setCancelHandler([current] { if (*current) (*current)->cancel(); });
    connect(needs, &Job::progress, all, &Job::reportProgress);
    const Where user{d->userPath, true, d->path};
    connect(needs, &Job::finished, this, [this, all, needs, current, user, p, describe](bool ok, const QString &message) {
        needs->deleteLater();
        if (!ok) {
            all->finish(false, message);
            return;
        }
        Job *app = runTransaction(this, user, [p](FlatpakInstallation *, FlatpakTransaction *tx, GError **error) -> gboolean {
            g_autoptr(GFile) file = g_file_new_for_path(p.constData());
            return flatpak_transaction_add_install_bundle(tx, file, nullptr, error);
        }, describe, true);
        *current = app;
        connect(app, &Job::progress, all, &Job::reportProgress);
        connect(app, &Job::finished, all, [all, app](bool ok2, const QString &message2) {
            app->deleteLater();
            all->finish(ok2, message2);
        });
    });
    return all;
}

Job *FlatpakBackend::installRef(const QString &path, const QString &name)
{
    const QByteArray data = readFile(path, 1 << 20);
    return runTransaction(this, Where{d->userPath, true, d->path}, [data](FlatpakInstallation *, FlatpakTransaction *tx, GError **error) -> gboolean {
        g_autoptr(GBytes) bytes = g_bytes_new(data.constData(), gsize(data.size()));
        return flatpak_transaction_add_install_flatpakref(tx, bytes, error);
    }, [name](const GError *e) { return downloadMessage(e, name); }, true);
}

QStringList FlatpakBackend::remoteUrls() const
{
    QStringList out;
    for (const bool user : {false, true}) {
        g_autoptr(GError) error = nullptr;
        auto inst = user ? openUserInstallation(d->userPath, &error) : openInstallation(d->path, &error);
        if (!inst)
            continue;
        g_autoptr(GPtrArray) remotes = flatpak_installation_list_remotes(inst.get(), nullptr, nullptr);
        for (guint i = 0; remotes && i < remotes->len; ++i) {
            g_autofree char *url = flatpak_remote_get_url(FLATPAK_REMOTE(g_ptr_array_index(remotes, i)));
            out << str(url);
        }
    }
    return out;
}

namespace {

bool sameUrl(const QString &a, const QString &b)
{
    auto norm = [](QString u) {
        while (u.endsWith(QLatin1Char('/')))
            u.chop(1);
        return u;
    };
    return !a.isEmpty() && norm(a) == norm(b);
}

bool knownUrl(const QString &url, const QStringList &known)
{
    for (const QString &k : known)
        if (sameUrl(url, k))
            return true;
    return false;
}

QByteArray gunzip(GBytes *compressed)
{
    QByteArray out;
    if (!compressed)
        return out;
    g_autoptr(GZlibDecompressor) dec = g_zlib_decompressor_new(G_ZLIB_COMPRESSOR_FORMAT_GZIP);
    g_autoptr(GInputStream) mem = g_memory_input_stream_new_from_bytes(compressed);
    g_autoptr(GInputStream) in = g_converter_input_stream_new(mem, G_CONVERTER(dec));
    char buf[65536];
    for (;;) {
        const gssize n = g_input_stream_read(in, buf, sizeof buf, nullptr, nullptr);
        if (n <= 0 || out.size() > (16 << 20))
            break;
        out.append(buf, n);
    }
    return out;
}

// Name, summary, developer and newest version from an AppStream XML document.
void readAppstream(const QByteArray &xml, FileInfo &info)
{
    QXmlStreamReader r(xml);
    bool versionSet = false;
    while (!r.atEnd()) {
        r.readNext();
        if (!r.isStartElement())
            continue;
        const bool localised = r.attributes().hasAttribute(QStringLiteral("xml:lang"));
        const auto n = r.name();
        if (n == QLatin1String("name") && !localised && info.name.isEmpty() && r.attributes().isEmpty())
            info.name = r.readElementText().trimmed();
        else if (n == QLatin1String("summary") && !localised && info.summary.isEmpty())
            info.summary = r.readElementText().trimmed();
        else if (n == QLatin1String("developer_name") && !localised && info.publisher.isEmpty())
            info.publisher = r.readElementText().trimmed();
        else if (n == QLatin1String("release") && !versionSet) {
            info.version = r.attributes().value(QStringLiteral("version")).toString();
            versionSet = true;
        }
    }
}

QString cachedIcon(const QString &id, GBytes *png)
{
    if (!png)
        return {};
    gsize len = 0;
    const auto *data = static_cast<const char *>(g_bytes_get_data(png, &len));
    return keepIcon(QByteArray(data, qsizetype(len)), id);
}

// A .flatpakref's Icon= picture: https only, at most 512 KiB, 10 s.
QByteArray fetchRefIcon(const QString &url)
{
    if (!refIconUrlAllowed(url))
        return {};
    QNetworkAccessManager nam;
    QNetworkRequest request{QUrl(url)};
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setTransferTimeout(10000);
    QNetworkReply *reply = nam.get(request);
    QByteArray data;
    bool tooBig = false;
    QEventLoop loop;
    QObject::connect(reply, &QNetworkReply::readyRead, &loop, [&] {
        data += reply->readAll();
        if (data.size() > 512 * 1024) {
            tooBig = true;
            reply->abort();
        }
    });
    QObject::connect(reply, &QNetworkReply::finished, &loop, &QEventLoop::quit);
    if (!reply->isFinished())
        loop.exec();
    data += reply->readAll();
    const bool ok = reply->error() == QNetworkReply::NoError && !tooBig && reply->url().scheme() == QLatin1String("https");
    delete reply;
    return ok ? data : QByteArray();
}

} // namespace

FileInfo inspectFlatpakBundle(const QString &path, const QStringList &knownRemoteUrls)
{
    FileInfo info;
    info.path = path;
    info.kind = FileKind::FlatpakBundle;
    info.size = QFileInfo(path).size();
    g_autoptr(GError) error = nullptr;
    g_autoptr(GFile) file = g_file_new_for_path(QFile::encodeName(path).constData());
    g_autoptr(FlatpakBundleRef) bundle = flatpak_bundle_ref_new(file, &error);
    if (!bundle || flatpak_ref_get_kind(FLATPAK_REF(bundle)) != FLATPAK_REF_KIND_APP) {
        info.error = QStringLiteral("This file isn't a Flatpak app RoninHub can read.");
        return info;
    }
    info.id = str(flatpak_ref_get_name(FLATPAK_REF(bundle)));
    if (str(flatpak_ref_get_arch(FLATPAK_REF(bundle))) != flatpakArch()) {
        info.error = QStringLiteral("This app is for another kind of computer (%1).").arg(str(flatpak_ref_get_arch(FLATPAK_REF(bundle))));
        return info;
    }
    g_autoptr(GBytes) appstream = flatpak_bundle_ref_get_appstream(bundle);
    readAppstream(gunzip(appstream), info);
    if (info.name.isEmpty())
        info.name = info.id;
    g_autoptr(GBytes) metadata = flatpak_bundle_ref_get_metadata(bundle);
    if (metadata) {
        gsize len = 0;
        const auto *m = static_cast<const char *>(g_bytes_get_data(metadata, &len));
        info.permissions = plainPermissions(QByteArray(m, qsizetype(len)));
    }
    g_autoptr(GBytes) icon128 = flatpak_bundle_ref_get_icon(bundle, 128);
    g_autoptr(GBytes) icon64 = icon128 ? nullptr : flatpak_bundle_ref_get_icon(bundle, 64);
    info.iconPath = cachedIcon(info.id, icon128 ? icon128 : icon64);
    // A bundle that names where it comes from gets that source for its updates.
    g_autofree char *origin = flatpak_bundle_ref_get_origin(bundle);
    info.addsSource = origin && *origin && !knownUrl(str(origin), knownRemoteUrls);
    return info;
}

FileInfo inspectFlatpakRef(const QString &path, const QStringList &knownRemoteUrls)
{
    FileInfo info;
    info.path = path;
    info.kind = FileKind::FlatpakRef;
    const QByteArray data = readFile(path, 1 << 20);
    g_autoptr(GKeyFile) kf = g_key_file_new();
    g_autoptr(GError) error = nullptr;
    if (data.isEmpty() || !g_key_file_load_from_data(kf, data.constData(), gsize(data.size()), G_KEY_FILE_NONE, nullptr)
        || !g_key_file_has_group(kf, "Flatpak Ref")) {
        info.error = QStringLiteral("This file isn't a Flatpak app RoninHub can read.");
        return info;
    }
    auto key = [&](const char *k) {
        g_autofree char *v = g_key_file_get_string(kf, "Flatpak Ref", k, nullptr);
        return str(v);
    };
    info.id = key("Name");
    info.name = key("Title").isEmpty() ? info.id : key("Title");
    const QString url = key("Url");
    info.publisher = QUrl(url).host();
    info.addsSource = !knownUrl(url, knownRemoteUrls);
    if (key("IsRuntime") == QLatin1String("true") || info.id.isEmpty() || url.isEmpty()) {
        info.error = QStringLiteral("This file isn't a Flatpak app RoninHub can read.");
        return info;
    }
    // Ask the app's server what the app may do, in a throwaway installation: nothing changes on this computer.
    QTemporaryDir scratch;
    g_autoptr(GFile) dir = g_file_new_for_path(QFile::encodeName(scratch.path()).constData());
    g_autoptr(FlatpakInstallation) inst = scratch.isValid() ? flatpak_installation_new_for_path(dir, TRUE, nullptr, &error) : nullptr;
    g_autoptr(GBytes) bytes = g_bytes_new(data.constData(), gsize(data.size()));
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
    g_autoptr(FlatpakRemoteRef) added = inst ? flatpak_installation_install_ref_file(inst, bytes, nullptr, &error) : nullptr;
#pragma GCC diagnostic pop
    // install_ref_file only sets up the source; the details come from the server
    g_autoptr(FlatpakRemoteRef) remoteRef =
        added ? flatpak_installation_fetch_remote_ref_sync(inst, flatpak_remote_ref_get_remote_name(added), FLATPAK_REF_KIND_APP,
                                                           flatpak_ref_get_name(FLATPAK_REF(added)), flatpak_ref_get_arch(FLATPAK_REF(added)),
                                                           flatpak_ref_get_branch(FLATPAK_REF(added)), nullptr, &error)
              : nullptr;
    if (!remoteRef) {
        qWarning("flatpak: %s", error ? error->message : "cannot read the flatpakref");
        info.error = looksLikeNetwork(error) || (error && error->domain == G_IO_ERROR)
                         ? QStringLiteral("Couldn't reach this app's source. Check your internet connection.")
                         : QStringLiteral("This file isn't a Flatpak app RoninHub can read.");
        return info;
    }
    info.size = qint64(flatpak_remote_ref_get_installed_size(remoteRef));
    info.iconPath = keepIcon(fetchRefIcon(key("Icon")), info.id);
    GBytes *metadata = flatpak_remote_ref_get_metadata(remoteRef);
    if (metadata) {
        gsize len = 0;
        const auto *m = static_cast<const char *>(g_bytes_get_data(metadata, &len));
        info.permissions = plainPermissions(QByteArray(m, qsizetype(len)));
    }
    return info;
}

QString flatpakFailureMessage(const QString &error, const QString &name)
{
    const QByteArray m = error.toUtf8();
    GError e{G_IO_ERROR, G_IO_ERROR_FAILED, const_cast<char *>(m.constData())};
    if (looksLikeNoSpace(error))
        return QStringLiteral("There isn't enough free space to install %1.").arg(name);
    return looksLikeNetwork(&e) ? QStringLiteral("Couldn't download %1. Check your internet connection.").arg(name)
                                : QStringLiteral("Couldn't install %1. Try again later.").arg(name);
}

int runFlatpakDiskWorker(const QStringList &args)
{
    const QString what = args.value(0);
    const Where where{{}, false, {}, args.value(1)};
    const auto say = [](const QString &line) {
        std::fputs((line + QLatin1Char('\n')).toUtf8().constData(), stdout);
        std::fflush(stdout);
    };
    if (what == QLatin1String("updates")) {
        g_autoptr(GError) error = nullptr;
        auto inst = openWhere(where, &error);
        g_autoptr(GPtrArray) refs = inst ? flatpak_installation_list_installed_refs_for_update(inst.get(), nullptr, &error) : nullptr;
        for (guint i = 0; refs && i < refs->len; ++i) {
            auto *r = FLATPAK_INSTALLED_REF(g_ptr_array_index(refs, i));
            if (flatpak_ref_get_kind(FLATPAK_REF(r)) != FLATPAK_REF_KIND_APP)
                continue;
            const InstalledFlatpak f = toInstalled(r);
            say((QStringList{QStringLiteral("U"), f.ref, f.remote, f.version} + asksFor(inst.get(), r).replaceInStrings(QStringLiteral("\t"), QStringLiteral(" "))).join(QLatin1Char('\t')));
        }
        if (!refs)
            qWarning("flatpak: %s", error ? error->message : "cannot list updates");
        return refs ? 0 : 1;
    }
    QObject owner;
    Job *job = nullptr;
    if (what == QLatin1String("install"))
        job = installIn(&owner, where, args.value(2), args.value(3), args.value(4));
    else if (what == QLatin1String("remove"))
        job = removeIn(&owner, where, args.value(2), args.value(3));
    else if (what == QLatin1String("update"))
        job = updateIn(&owner, where, args.value(2));
    else if (what == QLatin1String("update-all"))
        job = updateAllIn(&owner, where);
    else if (what == QLatin1String("remove-unused"))
        job = removeUnusedIn(&owner, where);
    if (!job || where.id.isEmpty())
        return 2;
    QObject::connect(job, &Job::progress, job, [say](int pct, const QString &phase) { say(QStringLiteral("P\t%1\t%2").arg(pct).arg(phase)); });
    QObject::connect(job, &Job::finished, job, [say](bool ok, const QString &message) {
        if (!ok)
            say(QStringLiteral("F\t") + message.simplified());
        QCoreApplication::exit(ok ? 0 : 1);
    });
    return QCoreApplication::exec();
}
