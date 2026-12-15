#pragma once
#include <QHash>
#include <QObject>
#include <QString>
#include <QStringList>
#include <functional>

// Desktop notifications with one action button.
struct INotifier {
    virtual ~INotifier() = default;
    virtual void notify(const QString &title, const QString &body, const QString &actionLabel, std::function<void()> onAction) = 0;
};

// org.freedesktop.Notifications on the session bus.
class DesktopNotifier : public QObject, public INotifier
{
    Q_OBJECT
public:
    explicit DesktopNotifier(QObject *parent = nullptr);
    void notify(const QString &title, const QString &body, const QString &actionLabel, std::function<void()> onAction) override;
    static QStringList actions(const QString &actionLabel);  // the Notify call's action list
    // the body as sent to a server with these capabilities
    static QString bodyText(const QString &body, const QStringList &capabilities);
    // a notice sent here is on its way or still on screen
    bool waiting() const { return m_sending > 0 || !m_actions.isEmpty(); }

signals:
    void settled();  // every notice sent here was clicked or closed

private slots:
    void actionInvoked(uint id, const QString &action);
    void closed(uint id, uint reason);

private:
    QHash<uint, std::function<void()>> m_actions;
    int m_sending = 0;  // Notify calls not answered yet
    QStringList m_capabilities;
    bool m_capabilitiesKnown = false;
    QStringList capabilities();  // the server's, asked once
    void settleIfDone();
};
