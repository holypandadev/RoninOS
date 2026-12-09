#include "job.h"

#include <QMetaObject>

void Job::reportProgress(int percent, const QString &phase)
{
    QMetaObject::invokeMethod(this, [this, percent, phase] {
        if (m_finished || (percent == m_percent && phase == m_phase))
            return;
        m_percent = qBound(0, percent, 100);
        m_phase = phase;
        emit progress(m_percent, m_phase);
    }, Qt::QueuedConnection);
}

void Job::finish(bool ok, const QString &message)
{
    QMetaObject::invokeMethod(this, [this, ok, message] {
        if (m_finished)
            return;
        m_finished = true;
        m_ok = ok;
        m_message = message;
        if (ok)
            m_percent = 100;
        emit finished(ok, message);
    }, Qt::QueuedConnection);
}

void Job::cancel()
{
    if (m_cancel)
        m_cancel();
}
