#include "cli.h"

#include <QCoreApplication>
#include <QEventLoop>
#include <QFileInfo>
#include <QScopeGuard>
#include <cstdio>

#include "appsdisks.h"
#include "defaultloader.h"
#include "disks.h"
#include "job.h"
#include "notifier.h"
#include <QTimer>

namespace {

void out(const QString &s) { std::fputs(qPrintable(s + QLatin1Char('\n')), stdout); }
const QString kListFailed = QStringLiteral("Couldn't check RoninOS for updates. Try again later.");
const QString kPartOfRoninOS = QStringLiteral("%1 is part of RoninOS and can't be removed.");

int fail(const QString &s)
{
    std::fputs(qPrintable(s + QLatin1Char('\n')), stderr);
    return 1;
}

void printApps(const QList<AppEntry> &apps)
{
    for (const auto &a : apps) {
        QStringList kinds;
        for (const auto &p : a.packages)
            kinds << (p.kind == AppPackage::Flatpak ? QStringLiteral("flatpak") : QStringLiteral("deb"));
        out(a.id + QLatin1Char('\t') + a.name + QLatin1Char('\t') + kinds.join(QLatin1Char(',')));
    }
}

// Runs the hub's queue to the end; fails with the first job's message.
int waitIdle(Hub *hub)
{
    bool ok = true;
    QString message;
    QObject::connect(hub, &Hub::jobFinished, hub, [&](const QString &, bool jobOk, const QString &m) {
        if (!jobOk && ok) {
            ok = false;
            message = m;
        }
    });
    if (hub->busy()) {
        QEventLoop loop;
        QObject::connect(hub, &Hub::idle, &loop, &QEventLoop::quit);
        loop.exec();
    }
    return ok ? 0 : fail(message.isEmpty() ? QStringLiteral("Something went wrong. Try again later.") : message);
}

// The update lists load in the background; the CLI waits for them.
void loadUpdates(Hub *hub)
{
    QEventLoop loop;
    QObject::connect(hub, &Hub::updatesRefreshed, &loop, &QEventLoop::quit);
    hub->refreshUpdateList();
    loop.exec();
}

// Opens a downloaded file the way its page does and waits until RoninHub has read it.
QVariantMap readFile(Hub *hub, const QString &path)
{
    QEventLoop loop;
    QObject::connect(hub, &Hub::fileChanged, &loop, [&] {
        if (hub->file().value(QStringLiteral("state")).toString() != QLatin1String("checking"))
            loop.quit();
    });
    hub->openFile(QFileInfo(path).absoluteFilePath());
    if (hub->file().value(QStringLiteral("state")).toString() == QLatin1String("checking"))
        loop.exec();
    return hub->file();
}

// disks | mount-disk <uuid> | unmount-disk <uuid> | disk-at-start <uuid> on|off | apps-disk [<uuid>|main]
int diskCommand(Hub *hub, const QStringList &args)
{
    const QString cmd = args.value(0), uuid = args.value(1);
    if (cmd == QLatin1String("disks")) {
        bool ok = false;
        for (const Disk &d : readDisks(&ok)) {
            QStringList is;
            for (const auto &[on, word] : {std::pair{d.system, "system"}, {d.managed, "fstab"}, {d.encrypted, "encrypted"}, {d.missing, "missing"},
                                           {d.atStart, "at-start"}, {d.readOnly, "read-only"}, {d.uuid == chosenAppsDisk(), "apps"}})
                if (on)
                    is << QLatin1String(word);
            out(QStringList{d.uuid, d.name, d.fstype, d.mountPoint, is.join(QLatin1Char(','))}.join(QLatin1Char('\t')));
        }
        return ok ? 0 : fail(QStringLiteral("Couldn't read this PC's disks. Try again."));
    }
    if (cmd == QLatin1String("apps-disk") && uuid.isEmpty()) {
        out(chosenAppsDisk().isEmpty() ? QStringLiteral("main") : chosenAppsDisk());
        return 0;
    }
    auto *helper = dynamic_cast<IDiskHelper *>(hub->debs());
    Job *job = nullptr;
    const QString on = args.value(2);
    if (!helper || uuid.isEmpty())
        return fail(QStringLiteral("Say which disk: roninhub --cli disks lists them."));
    if (cmd == QLatin1String("mount-disk"))
        job = helper->mountDisk(uuid);
    else if (cmd == QLatin1String("unmount-disk"))
        job = helper->unmountDisk(uuid);
    else if (cmd == QLatin1String("disk-at-start") && (on == QLatin1String("on") || on == QLatin1String("off")))
        job = helper->setDiskAtStart(uuid, on == QLatin1String("on"));
    else if (cmd == QLatin1String("apps-disk"))
        job = helper->setAppsDisk(uuid == QLatin1String("main") ? QString() : uuid);
    else
        return fail(QStringLiteral("usage: roninhub --cli disks | mount-disk <uuid> | unmount-disk <uuid> | disk-at-start <uuid> on|off | apps-disk [<uuid>|main]"));
    QEventLoop loop;
    QObject::connect(job, &Job::finished, &loop, &QEventLoop::quit);
    loop.exec();
    return job->ok() ? 0 : fail(job->message());
}

} // namespace

int lingerSeconds()
{
    bool ok = false;
    const int s = qEnvironmentVariableIntValue("RONINHUB_CHECK_LINGER", &ok);
    return ok && s >= 0 ? s : 3600;
}

int runCli(int argc, char *argv[])
{
    QCoreApplication app(argc, argv);
    // Plain messages only; technical detail with RONINHUB_DEBUG=1.
    if (qEnvironmentVariableIsEmpty("RONINHUB_DEBUG"))
        qInstallMessageHandler([](QtMsgType type, const QMessageLogContext &, const QString &msg) {
            if (type == QtFatalMsg)
                std::fputs(qPrintable(msg + QLatin1Char('\n')), stderr);
        });
    QStringList args = app.arguments().mid(1);
    args.removeAll(QStringLiteral("--cli"));
    const QString cmd = args.value(0);
    const QString arg = args.value(1);

    Hub *hub = makeHub(&app);
    // whatever the command started in the background ends before the program does
    const auto settle = qScopeGuard([hub] { hub->settle(); });
    if (cmd == QLatin1String("file-info") || cmd == QLatin1String("install-file")) {
        hub->load();  // what is installed; works without a catalogue too
        const QVariantMap f = readFile(hub, arg);
        if (cmd == QLatin1String("install-file")) {
            if (!f.value(QStringLiteral("error")).toString().isEmpty())
                return fail(f.value(QStringLiteral("error")).toString());
            hub->installFile();
            return waitIdle(hub);
        }
        out(QStringLiteral("name: ") + f.value(QStringLiteral("name")).toString());
        out(QStringLiteral("id: ") + f.value(QStringLiteral("id")).toString());
        out(QStringLiteral("type: ") + f.value(QStringLiteral("typeLabel")).toString());
        out(QStringLiteral("version: ") + f.value(QStringLiteral("version")).toString());
        out(QStringLiteral("publisher: ") + f.value(QStringLiteral("publisher")).toString());
        out(QStringLiteral("size: ") + QString::number(f.value(QStringLiteral("size")).toLongLong()));
        out(QStringLiteral("icon: ") + f.value(QStringLiteral("icon")).toString());
        out(QStringLiteral("pulls in: ") + f.value(QStringLiteral("pullsIn")).toStringList().join(QStringLiteral(", ")));
        for (const QString &p : f.value(QStringLiteral("permissions")).toStringList())
            out(QStringLiteral("permission: ") + p);
        for (const QString &w : f.value(QStringLiteral("warnings")).toStringList())
            out(QStringLiteral("warning: ") + w);
        if (!f.value(QStringLiteral("note")).toString().isEmpty())
            out(QStringLiteral("note: ") + f.value(QStringLiteral("note")).toString());
        const QString error = f.value(QStringLiteral("error")).toString();
        return error.isEmpty() ? 0 : fail(error);
    }
    if (cmd.startsWith(QLatin1String("disk")) || cmd == QLatin1String("mount-disk") || cmd == QLatin1String("unmount-disk") || cmd == QLatin1String("apps-disk"))
        return diskCommand(hub, args);
    hub->load();
    if (hub->state() == QLatin1String("error"))
        return fail(hub->message());
    const Catalog &cat = hub->catalog();

    if (cmd == QLatin1String("list")) {
        printApps(cat.apps());
        return 0;
    }
    if (cmd == QLatin1String("search")) {
        printApps(cat.search(args.mid(1).join(QLatin1Char(' '))));
        return 0;
    }
    if (cmd == QLatin1String("installed")) {
        for (const auto &r : hub->library()->rows())
            out(r.appId + QLatin1Char('\t') + r.kind + QLatin1Char('\t') + r.version);
        return 0;
    }
    if (cmd == QLatin1String("library")) {
        for (const auto &r : hub->library()->rows())
            out(r.appId + QLatin1Char('\t') + r.kind + QLatin1Char('\t') + r.version + QLatin1Char('\t') + r.summary);
        return 0;
    }
    // The timer's check: fetch the lists, write updates.json, say "Updates available" when there
    // are more; stays (up to an hour) so a click on that notice can open RoninHub.
    if (cmd == QLatin1String("check")) {
        sayOfflineResult(hub, true);
        hub->load();
        QEventLoop loop;
        QObject::connect(hub, &Hub::checked, &loop, &QEventLoop::quit);
        hub->checkInBackground();
        loop.exec();
        out(QString::number(hub->updates()->rows().size()));
        auto *notifier = dynamic_cast<DesktopNotifier *>(hub->notifier());
        if (notifier && notifier->waiting()) {
            QObject::connect(notifier, &DesktopNotifier::settled, &loop, &QEventLoop::quit);
            QTimer::singleShot(lingerSeconds() * 1000, &loop, &QEventLoop::quit);
            loop.exec();
        }
        // a check that couldn't look, or that the helper was too busy for, ends in failure: the
        // timer's service tries again soon
        return hub->listFailed() || hub->checkTurnedAway() ? 1 : 0;
    }
    if (cmd == QLatin1String("updates")) {
        loadUpdates(hub);
        for (const auto &r : hub->updates()->rows())
            out(r.appId + QLatin1Char('\t') + r.kind + QLatin1Char('\t') + r.detail);
        for (const QString &s : hub->skippedSources())
            out(s);
        // a list that couldn't be read is not "no updates"
        return hub->listFailed() ? fail(kListFailed) : 0;
    }
    if (cmd == QLatin1String("sources")) {
        for (const QVariant &v : hub->sources()) {
            const QVariantMap m = v.toMap();
            out(m.value(QStringLiteral("name")).toString() + QLatin1Char('\t') + m.value(QStringLiteral("url")).toString() + QLatin1Char('\t')
                + m.value(QStringLiteral("file")).toString());
        }
        return 0;
    }
    if (cmd == QLatin1String("remove-source")) {
        hub->removeSource(arg);
        return waitIdle(hub);
    }
    if (cmd == QLatin1String("update-all")) {
        loadUpdates(hub);
        hub->updateAll();   // what could be read still updates
        const int rc = waitIdle(hub);
        return hub->listFailed() ? fail(kListFailed) : rc;
    }
    if (cmd == QLatin1String("remove")
        && (args.value(2) == QLatin1String("appimage") || ((args.value(2) == QLatin1String("deb") || args.value(2) == QLatin1String("flatpak")) && !cat.find(arg)))) {
        // an AppImage, or a .deb or Flatpak app installed from a downloaded file or another source
        bool known = false;
        for (const auto &r : hub->library()->rows())
            known = known || (r.appId == arg && r.kind == args.value(2));
        if (!known)
            return fail(QStringLiteral("%1 isn't installed.").arg(arg));
        if (!hub->removable(arg, args.value(2)))
            return fail(kPartOfRoninOS.arg(arg));
        hub->remove(arg, args.value(2));
        return waitIdle(hub);
    }
    if (cmd == QLatin1String("install") || cmd == QLatin1String("remove")) {
        const AppEntry *e = cat.find(arg);
        if (!e)
            return fail(QStringLiteral("No app called %1 in the store.").arg(arg));
        QString kind = args.value(2);
        if (kind.isEmpty())
            kind = hub->app(arg).value(QStringLiteral("preferredKind")).toString();
        if (kind != QLatin1String("flatpak") && kind != QLatin1String("deb"))
            return fail(QStringLiteral("Choose flatpak or deb."));
        if (!e->package(kind == QLatin1String("deb") ? AppPackage::Deb : AppPackage::Flatpak))
            return fail(QStringLiteral("%1 is not available as %2.").arg(e->name, kind));
        if (cmd == QLatin1String("install"))
            hub->install(arg, kind);
        else if (!hub->removable(arg, kind))
            return fail(kPartOfRoninOS.arg(e->name));
        else
            hub->remove(arg, kind);
        return waitIdle(hub);
    }
    return fail(QStringLiteral("usage: roninhub --cli list | search <text> | installed | updates | update-all | install <id> [flatpak|deb] | remove <id> [flatpak|deb|appimage] | file-info <file> | install-file <file> | library | sources | remove-source <file>"));
}
