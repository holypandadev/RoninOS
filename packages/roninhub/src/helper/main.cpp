#include <QCoreApplication>
#include <QDBusConnection>
#include <QDBusError>
#include <QSocketNotifier>
#include <csignal>
#include <cstdio>
#include <sys/socket.h>
#include <unistd.h>

#include "service.h"

static int termPipe[2] = {-1, -1};
static void onTerm(int)
{
    char c = 1;
    (void)!write(termPipe[0], &c, 1);
}

int main(int argc, char *argv[])
{
    // apt keeps what it checks a list's signature with, and what is installed, in here: /tmp is in memory, and full it
    // made every list "not signed" and no app could be removed (27 Dec)
    qputenv("TMPDIR", "/var/tmp");
    QCoreApplication app(argc, argv);
    auto bus = QDBusConnection::systemBus();
    if (!bus.isConnected()) {
        std::fprintf(stderr, "roninhub-helper: no system bus\n");
        return 1;
    }
    HubService service;
    // SIGTERM (a shutdown; systemd sends it to the helper alone: KillMode=mixed) stops the helper
    // only once the apt work running is done; roninhub-helper.service gives it 30 minutes.
    if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, termPipe) == 0) {
        auto *term = new QSocketNotifier(termPipe[1], QSocketNotifier::Read, &app);
        QObject::connect(term, &QSocketNotifier::activated, &app, [&service, term] {
            char c;
            (void)!read(termPipe[1], &c, 1);
            term->setEnabled(false);
            std::fprintf(stderr, "roninhub-helper: stopping once the work running is done\n");
            service.stopWhenIdle([] { QCoreApplication::quit(); });
        });
        struct sigaction sa = {};
        sa.sa_handler = onTerm;
        sigemptyset(&sa.sa_mask);
        sa.sa_flags = SA_RESTART;
        sigaction(SIGTERM, &sa, nullptr);
    }
    service.startRepair();
    if (!service.exportOn(bus)) {
        std::fprintf(stderr, "roninhub-helper: cannot export the object\n");
        return 1;
    }
    if (!bus.registerService(QStringLiteral("org.roninos.Hub1"))) {
        std::fprintf(stderr, "roninhub-helper: %s\n", qPrintable(bus.lastError().message()));
        return 1;
    }
    return app.exec();
}
