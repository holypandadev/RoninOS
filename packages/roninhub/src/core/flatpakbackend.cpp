#include "flatpakbackend.h"

#include <QThread>
#include <QtGlobal>

#pragma push_macro("signals")
#undef signals
#include <flatpak.h>
#pragma pop_macro("signals")

struct FlatpakBackend::Private {
    QString path;  // empty: the system installation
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
template<typename AddOps>
Job *runTransaction(QObject *parent, const QString &path, AddOps addOps, std::function<QString(const GError *)> describe)
{
    auto *job = new Job(parent);
    GCancellable *cancellable = g_cancellable_new();
    job->setCancelHandler([cancellable] { g_cancellable_cancel(cancellable); });
    QThread *thread = QThread::create([job, path, addOps, describe, cancellable] {
        g_autoptr(GError) error = nullptr;
        auto inst = openInstallation(path, &error);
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
            ok = addOps(inst.get(), tx, &error);
        }
        if (ok && !flatpak_transaction_is_empty(tx))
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

QString flatpakArch() { return QString::fromUtf8(flatpak_get_default_arch()); }

FlatpakBackend::FlatpakBackend(QObject *parent)
    : QObject(parent), d(new Private)
{
    d->path = qEnvironmentVariable("RONINHUB_FLATPAK_INSTALLATION");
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
    g_autoptr(GError) error = nullptr;
    auto inst = openInstallation(d->path, &error);
    if (!inst)
        return out;
    g_autoptr(GPtrArray) refs = flatpak_installation_list_installed_refs_by_kind(inst.get(), FLATPAK_REF_KIND_APP, nullptr, &error);
    if (!refs)
        return out;
    for (guint i = 0; i < refs->len; ++i)
        out << toInstalled(FLATPAK_INSTALLED_REF(g_ptr_array_index(refs, i)));
    return out;
}

QList<InstalledFlatpak> FlatpakBackend::updates() const
{
    QList<InstalledFlatpak> out;
    g_autoptr(GError) error = nullptr;
    auto inst = openInstallation(d->path, &error);
    if (!inst)
        return out;
    g_autoptr(GPtrArray) refs = flatpak_installation_list_installed_refs_for_update(inst.get(), nullptr, &error);
    if (!refs) {
        qWarning("flatpak: %s", error ? error->message : "cannot list updates");
        return out;
    }
    for (guint i = 0; i < refs->len; ++i) {
        auto *r = FLATPAK_INSTALLED_REF(g_ptr_array_index(refs, i));
        if (flatpak_ref_get_kind(FLATPAK_REF(r)) == FLATPAK_REF_KIND_APP)
            out << toInstalled(r);
    }
    return out;
}

Job *FlatpakBackend::install(const QString &ref, const QString &remote, const QString &name)
{
    const QByteArray r = ref.toUtf8();
    const QByteArray wanted = remote.toUtf8();
    return runTransaction(this, d->path, [r, wanted](FlatpakInstallation *inst, FlatpakTransaction *tx, GError **error) -> gboolean {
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
        return looksLikeNetwork(e) ? QStringLiteral("Couldn't download %1. Check your internet connection.").arg(name)
                                   : QStringLiteral("Couldn't install %1. Try again later.").arg(name);
    });
}

Job *FlatpakBackend::remove(const QString &ref, const QString &name)
{
    const QByteArray r = ref.toUtf8();
    return runTransaction(this, d->path, [r](FlatpakInstallation *, FlatpakTransaction *tx, GError **error) -> gboolean {
        return flatpak_transaction_add_uninstall(tx, r.constData(), error);
    }, [name](const GError *) { return QStringLiteral("Couldn't remove %1. Try again later.").arg(name); });
}

Job *FlatpakBackend::updateAll()
{
    return runTransaction(this, d->path, [](FlatpakInstallation *inst, FlatpakTransaction *tx, GError **error) -> gboolean {
        g_autoptr(GPtrArray) refs = flatpak_installation_list_installed_refs_for_update(inst, nullptr, error);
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
