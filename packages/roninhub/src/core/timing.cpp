#include "timing.h"
#include <QElapsedTimer>
#include <QHash>
#include <QMutex>
#include <cstdio>

namespace {
QElapsedTimer &timingClock()
{
    static QElapsedTimer t;
    return t;
}
bool enabled()
{
    static const bool on = qEnvironmentVariableIsSet("RONINHUB_TIMING");
    return on;
}
}  // namespace

void timingStart()
{
    if (enabled() && !timingClock().isValid())
        timingClock().start();
}

void timingMark(const QString &event)
{
    if (!enabled())
        return;
    static QMutex lock;
    static QHash<QString, int> seen;
    QMutexLocker locker(&lock);
    if (!timingClock().isValid())
        timingClock().start();
    // repeated events (each icon drawn): the 1st, 8th, 16th, 32nd
    const int n = ++seen[event];
    if (n != 1 && n != 8 && n != 16 && n != 32)
        return;
    std::fprintf(stderr, "roninhub-timing %lld %s #%d\n", static_cast<long long>(timingClock().elapsed()), qPrintable(event), n);
    std::fflush(stderr);
}
