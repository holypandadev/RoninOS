#pragma once
#include <QObject>
#include <QProcess>

#include "rules.h"

// Runs apt-get with a fixed argument list (no shell), reporting progress from APT::Status-Fd.
class AptRunner : public QObject
{
    Q_OBJECT
public:
    explicit AptRunner(QObject *parent = nullptr);
    // dir: where it runs (apt-get download leaves its file there)
    void start(const QStringList &args, AptMode mode, const QString &dir = {});
    bool isRunning() const;
    AptMode mode() const { return m_mode; }
    // ends the apt-get running (SIGTERM): for a download only, which leaves nothing half-installed
    void cancel();

    // Synchronous helpers for quick read-only queries (simulations).
    static QString simulate(const QStringList &args, int *exitCode = nullptr);

signals:
    void progress(int percent, const QString &phase);
    void finished(bool ok, const QString &output);

private:
    QProcess *m_proc = nullptr;
    AptMode m_mode = AptMode::Install;
    QByteArray m_buffer;
    QString m_tail;
};
