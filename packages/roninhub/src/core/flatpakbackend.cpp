#include "flatpakbackend.h"
#include "localfile.h"
#include <QEventLoop>
#include <QNetworkReply>
#include <QNetworkAccessManager>
#include <QPointer>
#include <memory>

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QSet>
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
};

InstallationPtr openWhere(const Where &w, GError **error)
{
    return w.user ? openUserInstallation(w.path, error) : openInstallation(w.path, error);
}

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
    GCancellable *cancellable = g_cancellable_new();
    job->setCancelHandler([cancellable] { g_cancellable_cancel(cancellable); });
    QThread *thread = QThread::create([job, where, addOps, describe, cancellable, fromFile] {
        g_autoptr(GError) error = nullptr;
        auto inst = openWhere(where, &error);
        if (!inst) {
            qWarning("flatpak: %s", error ? error->message : "no installation");
            job->finish(false, describe(error));
            g_object_unref(cancellable);
            return;
        }
        g_autoptr(FlatpakTransaction) tx = flatpak_transaction_new_for_installation(inst.get(), cancellable, &error);
        bool ok = tx != nullptr;
        TransactionContext ctx{job};
        if (ok) {
            flatpak_transaction_set_no_interaction(tx, TRUE);
            g_signal_connect(tx, "new-operation", G_CALLBACK(onNewOperation), &ctx);
            g_signal_connect(tx, "operation-done", G_CALLBACK(onOperationDone), &ctx);
            g_signal_connect(tx, "ready", G_CALLBACK(onReady), &ctx);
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
        g_object_unref(cancellable);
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

QList<InstalledFlatpak> FlatpakBackend::installedApps() const
{
    QList<InstalledFlatpak> out;
    QSet<QString> seen;
    for (const bool user : {false, true}) {
        g_autoptr(GError) error = nullptr;
        auto inst = user ? openUserInstallation(d->userPath, &error) : openInstallation(d->path, &error);
        if (!inst)
            continue;
        g_autoptr(GPtrArray) refs = flatpak_installation_list_installed_refs_by_kind(inst.get(), FLATPAK_REF_KIND_APP, nullptr, &error);
        for (guint i = 0; refs && i < refs->len; ++i) {
            InstalledFlatpak f = toInstalled(FLATPAK_INSTALLED_REF(g_ptr_array_index(refs, i)));
            f.user = user;
            // A bundle that didn't say where it comes from gets a remote with no URL: nothing updates it.
            g_autoptr(FlatpakRemote) remote = flatpak_installation_get_remote_by_name(inst.get(), f.remote.toUtf8().constData(), nullptr, nullptr);
            g_autofree char *url = remote ? flatpak_remote_get_url(remote) : nullptr;
            f.updatable = url && *url;
            if (!seen.contains(f.ref)) {  // the system copy wins when both have it
                seen.insert(f.ref);
                out << f;
            }
        }
    }
    return out;
}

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
                out << f;
            }
        }
    }
    return out;
}

Job *FlatpakBackend::install(const QString &ref, const QString &remote, const QString &name)
{
    const QByteArray r = ref.toUtf8();
    const QByteArray wanted = remote.toUtf8();
    return runTransaction(this, Where{d->path}, [r, wanted](FlatpakInstallation *inst, FlatpakTransaction *tx, GError **error) -> gboolean {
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

Job *FlatpakBackend::remove(const QString &ref, const QString &name)
{
    const QByteArray r = ref.toUtf8();
    // The installation that holds it: the system's, else the user's own.
    Where where{d->path};
    {
        g_autoptr(GError) error = nullptr;
        auto system = openInstallation(d->path, &error);
        g_autoptr(FlatpakRef) parsed = flatpak_ref_parse(r.constData(), nullptr);
        g_autoptr(FlatpakInstalledRef) there =
            system && parsed ? flatpak_installation_get_installed_ref(system.get(), flatpak_ref_get_kind(parsed), flatpak_ref_get_name(parsed),
                                                                      flatpak_ref_get_arch(parsed), flatpak_ref_get_branch(parsed), nullptr, nullptr)
                             : nullptr;
        if (!there)
            where = Where{d->userPath, true, d->path};
    }
    return runTransaction(this, where, [r](FlatpakInstallation *, FlatpakTransaction *tx, GError **error) -> gboolean {
        return flatpak_transaction_add_uninstall(tx, r.constData(), error);
    }, [name](const GError *) { return QStringLiteral("Couldn't remove %1. Try again later.").arg(name); });
}

// What `flatpak uninstall --unused` removes, in the system's installation then the user's own.
Job *FlatpakBackend::removeUnused()
{
    auto addUnused = [](FlatpakInstallation *inst, FlatpakTransaction *tx, GError **error) -> gboolean {
        g_autoptr(GPtrArray) refs = flatpak_installation_list_unused_refs(inst, nullptr, nullptr, error);
        if (!refs)
            return FALSE;
        for (guint i = 0; i < refs->len; ++i) {
            g_autofree char *ref = flatpak_ref_format_ref(FLATPAK_REF(g_ptr_array_index(refs, i)));
            if (!flatpak_transaction_add_uninstall(tx, ref, error))
                return FALSE;
        }
        return TRUE;
    };
    auto describe = [](const GError *) { return QStringLiteral("Couldn't free the space the removed app used. Try again later."); };
    auto *all = new Job(this);
    Job *system = runTransaction(this, Where{d->path}, addUnused, describe);
    const Where user{d->userPath, true, d->path};
    connect(system, &Job::finished, this, [this, all, system, user, addUnused, describe](bool ok, const QString &message) {
        system->deleteLater();
        Job *mine = runTransaction(this, user, addUnused, describe);
        connect(mine, &Job::finished, all, [all, mine, ok, message](bool ok2, const QString &message2) {
            mine->deleteLater();
            all->finish(ok && ok2, ok ? message2 : message);
        });
    });
    return all;
}

Job *FlatpakBackend::updateAll()
{
    // The system's apps, then the user's own; one job for both.
    auto *all = new Job(this);
    Job *system = updateAllIn(this, Where{d->path});
    const Where user{d->userPath, true, d->path};
    connect(system, &Job::progress, all, [all](int pct, const QString &phase) { all->reportProgress(pct / 2, phase); });
    connect(system, &Job::finished, this, [this, all, system, user](bool ok, const QString &message) {
        system->deleteLater();
        Job *mine = updateAllIn(this, user);
        connect(mine, &Job::progress, all, [all](int pct, const QString &phase) { all->reportProgress(50 + pct / 2, phase); });
        connect(mine, &Job::finished, all, [all, mine, ok, message](bool ok2, const QString &message2) {
            mine->deleteLater();
            all->finish(ok && ok2, ok ? message2 : message);
        });
    });
    return all;
}

Job *FlatpakBackend::update(const QString &ref, bool user)
{
    const QByteArray r = ref.toUtf8();
    const Where where = user ? Where{d->userPath, true, d->path} : Where{d->path};
    return runTransaction(this, where, [r](FlatpakInstallation *, FlatpakTransaction *tx, GError **error) -> gboolean {
        return flatpak_transaction_add_update(tx, r.constData(), nullptr, nullptr, error);
    }, [](const GError *e) {
        return looksLikeNetwork(e) ? QStringLiteral("Couldn't download the app update. Check your internet connection.")
                                   : QStringLiteral("Couldn't update the app. Try again later.");
    });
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
