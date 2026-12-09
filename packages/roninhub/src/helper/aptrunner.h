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
    void start(const QStringList &args, AptMode mode);
    bool isRunning() const;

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
