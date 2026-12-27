#include "boundedrun.h"

#include <QElapsedTimer>
#include <QProcess>
#include <QProcessEnvironment>
#include <signal.h>
#include <unistd.h>

namespace {

void prepare(QProcess &p)
{
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert(QStringLiteral("LC_ALL"), QStringLiteral("C.UTF-8"));  // messages are parsed
    env.remove(QStringLiteral("LANGUAGE"));  // gettext reads it before C.UTF-8 (review 20 Dec)
    env.insert(QStringLiteral("TMPDIR"), QStringLiteral("/var/tmp"));  // apt fails with a full /tmp, which is in memory
    p.setProcessEnvironment(env);
    // a group of its own: what it starts (dpkg-deb runs tar and a decompressor) goes with it
    p.setChildProcessModifier([] { ::setpgid(0, 0); });
}

// Kills whatever is left of the program's group, the program itself included. The group's id is
// not given to another process while any member lives, so this never reaches a stranger.
void killGroup(qint64 pid)
{
    if (pid > 0)
        ::kill(-pid_t(pid), SIGKILL);
}

// Reads `from` until it ends, the time runs out or more than maxBytes came (maxBytes < 0: its
// output goes nowhere and only the time counts). False when a limit was passed.
bool drain(QProcess &from, const QElapsedTimer &t, int timeoutMs, qint64 maxBytes, QByteArray *out)
{
    for (;;) {
        const bool running = from.state() != QProcess::NotRunning;
        if (maxBytes >= 0) {
            *out += from.readAllStandardOutput();
            if (out->size() > maxBytes) {
                out->truncate(maxBytes);
                return false;
            }
        }
        if (!running)
            return true;
        const qint64 left = timeoutMs - t.elapsed();
        if (left <= 0)
            return false;
        const int wait = int(qMin<qint64>(left, 200));
        if (maxBytes < 0 || !from.waitForReadyRead(wait))
            from.waitForFinished(wait);
    }
}

int exitOf(const QProcess &p, bool withinLimits)
{
    if (!withinLimits || p.error() == QProcess::FailedToStart || p.exitStatus() != QProcess::NormalExit)
        return -1;
    return p.exitCode();
}

void stop(QProcess &p)
{
    if (p.state() != QProcess::NotRunning) {
        p.kill();
        p.waitForFinished(2000);
    }
}

}  // namespace

QByteArray boundedRun(const QString &program, const QStringList &args, int timeoutMs, qint64 maxBytes, int *exitCode, bool merged)
{
    QProcess p;
    prepare(p);
    if (merged)
        p.setProcessChannelMode(QProcess::MergedChannels);
    else
        p.setStandardErrorFile(QProcess::nullDevice());  // never piles up unread
    if (maxBytes < 0)
        p.setStandardOutputFile(QProcess::nullDevice());
    QElapsedTimer t;
    t.start();
    p.start(program, args);
    const qint64 pid = p.processId();
    QByteArray out;
    const bool within = drain(p, t, timeoutMs, maxBytes, &out);
    killGroup(pid);
    if (!within)
        stop(p);
    if (exitCode)
        *exitCode = exitOf(p, within);
    return out;
}

QByteArray boundedPipe(const QString &first, const QStringList &firstArgs, const QString &second, const QStringList &secondArgs,
                       int timeoutMs, qint64 maxBytes, int *exitCode)
{
    QProcess a, b;
    prepare(a);
    prepare(b);
    a.setStandardErrorFile(QProcess::nullDevice());
    b.setStandardErrorFile(QProcess::nullDevice());
    a.setStandardOutputProcess(&b);
    QElapsedTimer t;
    t.start();
    a.start(first, firstArgs);
    b.start(second, secondArgs);
    const qint64 pa = a.processId(), pb = b.processId();
    QByteArray out;
    bool within = drain(b, t, timeoutMs, maxBytes, &out);
    // the reader can be done before the writer is (tar has its member): the writer gets the time left
    if (within) {
        while (a.state() != QProcess::NotRunning && t.elapsed() < timeoutMs)
            a.waitForFinished(int(qMin<qint64>(timeoutMs - t.elapsed(), 200)));
        within = a.state() == QProcess::NotRunning;
    }
    killGroup(pa);
    killGroup(pb);
    if (!within) {
        stop(a);
        stop(b);
    }
    if (exitCode)
        *exitCode = exitOf(b, within);
    return out;
}
