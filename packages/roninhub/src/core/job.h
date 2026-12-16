#pragma once
#include <QObject>
#include <QString>

// One long action (install, remove, update). Progress and the end arrive as signals on the
// thread that owns the Job; the work itself may run elsewhere.
class Job : public QObject
{
    Q_OBJECT
    Q_PROPERTY(int percent READ percent NOTIFY progress)
    Q_PROPERTY(QString phase READ phase NOTIFY progress)
public:
    explicit Job(QObject *parent = nullptr) : QObject(parent) {}
    int percent() const { return m_percent; }
    QString phase() const { return m_phase; }
    bool isFinished() const { return m_finished; }
    bool ok() const { return m_ok; }
    QString message() const { return m_message; }
    // why the helper refused it, by its error's name ("Busy", "NotAllowed"); empty otherwise
    QString refusal() const { return m_refusal; }

    // Thread-safe: queued onto the Job's thread.
    void reportProgress(int percent, const QString &phase);
    void finish(bool ok, const QString &message = {}, const QString &refusal = {});

    void cancel();
    bool canCancel() const { return bool(m_cancel); }
    void setCancelHandler(std::function<void()> handler) { m_cancel = std::move(handler); }

signals:
    void progress(int percent, const QString &phase);
    void finished(bool ok, const QString &message);

private:
    int m_percent = 0;
    QString m_phase;
    bool m_finished = false;
    bool m_ok = false;
    QString m_message;
    QString m_refusal;
    std::function<void()> m_cancel;
};
