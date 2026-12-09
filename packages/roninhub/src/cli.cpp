#include "cli.h"

#include <QCoreApplication>
#include <QEventLoop>
#include <cstdio>

#include "defaultloader.h"

namespace {

void out(const QString &s) { std::fputs(qPrintable(s + QLatin1Char('\n')), stdout); }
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

} // namespace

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
    if (cmd == QLatin1String("updates")) {
        loadUpdates(hub);
        for (const auto &r : hub->updates()->rows())
            out(r.appId + QLatin1Char('\t') + r.kind + QLatin1Char('\t') + r.detail);
        return 0;
    }
    if (cmd == QLatin1String("update-all")) {
        loadUpdates(hub);
        hub->updateAll();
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
        else
            hub->remove(arg, kind);
        return waitIdle(hub);
    }
    return fail(QStringLiteral("usage: roninhub --cli list | search <text> | installed | updates | update-all | install <id> [flatpak|deb] | remove <id> [flatpak|deb]"));
}
