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

    // the phase of one that hasn't begun: its turn comes when something else on the PC ends
    static QString waitingPhase() { return QStringLiteral("Waiting for another task to finish"); }
    bool isWaiting() const { return m_phase == waitingPhase(); }

    // Thread-safe: queued onto the Job's thread.
    void reportProgress(int percent, const QString &phase);
    void finish(bool ok, const QString &message = {}, const QString &refusal = {});

    void cancel();
    bool canCancel() const { return bool(m_cancel); }
    // onlyByHand: someone else runs it and ends it in its own time, or not at all (refuseCancel): for a person
    // who asks, never for the queue to stop it and go on at once
    void setCancelHandler(std::function<void()> handler, bool onlyByHand = false);
    bool stopsAtOnce() const { return canCancel() && !m_onlyByHand; }
    void refuseCancel() { emit cancelRefused(); }   // it had gone too far to be stopped: it goes on

signals:
    void progress(int percent, const QString &phase);
    void finished(bool ok, const QString &message);
    void canCancelChanged();
    void cancelRefused();

private:
    int m_percent = 0;
    QString m_phase;
    bool m_finished = false;
    bool m_ok = false;
    QString m_message;
    QString m_refusal;
    std::function<void()> m_cancel;
    bool m_onlyByHand = false;
};
