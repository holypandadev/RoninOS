#include "commands.h"

#include <QProcess>
#include <QTimer>
#include <memory>
#include <unistd.h>

int ProcessCommands::run(const QString &program, const QStringList &args, QString *out)
{
    QProcess p;
    p.setStandardInputFile(QProcess::nullDevice());  // nothing run here reads from RoninHub
    // output nobody reads goes nowhere: a pipe closed after the command would kill what it started
    // (gio launch's app) with SIGPIPE at its first line (VM, 19 Dec)
    p.setStandardErrorFile(QProcess::nullDevice());
    if (!out)
        p.setStandardOutputFile(QProcess::nullDevice());
    p.start(program, args);
    if (!p.waitForStarted(2000) || !p.waitForFinished(5000)) {
        p.kill();
        p.waitForFinished(500);
        return -1;
    }
    if (out)
        *out = QString::fromUtf8(p.readAllStandardOutput());
    return p.exitStatus() == QProcess::NormalExit ? p.exitCode() : -1;
}

// review 20 Dec: Open waited for gio on the window's thread, up to 5 s with a slow app: RoninHub froze
void ProcessCommands::start(const QString &program, const QStringList &args, std::function<void(int)> done)
{
    auto *p = new QProcess;
    p->setStandardInputFile(QProcess::nullDevice());
    p->setStandardErrorFile(QProcess::nullDevice());   // as run(): never a pipe the app could die on
    p->setStandardOutputFile(QProcess::nullDevice());
    auto finish = [p, done = std::move(done), fired = false](int code) mutable {
        if (fired)
            return;   // once only: an error can come after finished
        fired = true;
        p->deleteLater();
        if (auto d = std::move(done))
            d(code);
    };
    auto shared = std::make_shared<decltype(finish)>(std::move(finish));
    QObject::connect(p, &QProcess::finished, p, [p, shared](int code, QProcess::ExitStatus status) {
        (*shared)(status == QProcess::NormalExit ? code : -1);
    });
    QObject::connect(p, &QProcess::errorOccurred, p, [shared](QProcess::ProcessError e) {
        if (e == QProcess::FailedToStart)
            (*shared)(-1);
    });
    QTimer::singleShot(15000, p, [p] { p->kill(); });   // finished then says -1
    // a session of its own, as startDetached gives: an app opened from RoninHub stays open when
    // RoninHub is closed from a terminal (Ctrl+C reaches the whole process group; audit 20 Dec)
    p->setChildProcessModifier([] { ::setsid(); });
    p->start(program, args);
}

void ProcessCommands::ask(const QString &program, const QStringList &args, int timeoutMs, std::function<void(int, const QString &)> done)
{
    auto *p = new QProcess;
    p->setStandardInputFile(QProcess::nullDevice());
    p->setStandardErrorFile(QProcess::nullDevice());
    auto once = std::make_shared<std::function<void(int, const QString &)>>(std::move(done));
    auto finish = [p, once](int code) {
        p->deleteLater();
        if (const auto d = std::exchange(*once, {}))   // once only: an error can come after finished
            d(code, QString::fromUtf8(p->readAllStandardOutput()));
    };
    QObject::connect(p, &QProcess::finished, p, [finish](int code, QProcess::ExitStatus status) { finish(status == QProcess::NormalExit ? code : -1); });
    QObject::connect(p, &QProcess::errorOccurred, p, [finish](QProcess::ProcessError e) {
        if (e == QProcess::FailedToStart)
            finish(-1);
    });
    QTimer::singleShot(timeoutMs, p, [p] { p->kill(); });
    p->start(program, args);
}
