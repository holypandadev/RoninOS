#pragma once
#include <QObject>
#include <QString>

class QWindow;

// org.roninos.Hub on the session bus. A second `roninhub --page updates` hands its page to the
// window already open (and brings it forward) instead of opening another one.
class WindowBus : public QObject
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.roninos.Hub")
    Q_PROPERTY(QString Page READ page WRITE setPage)
public:
    explicit WindowBus(QWindow *window);
    QString page() const;
    void setPage(const QString &page);  // pages a launch may ask for; others are ignored
    bool claim();  // registers the service; false when another RoninHub has it

public Q_SLOTS:
    void Show(const QString &page, const QString &activationToken);

private:
    QWindow *m_window;
};

// Puts the window in front, back from minimized or hidden, at the size it has.
void bringForward(QWindow *window);
// The pages `--page` takes: discover, library, updates, desktop, drivers, disks, settings, about.
bool isLaunchPage(const QString &page);
// The value after --page, or empty.
QString pageArgument(const QStringList &args);
// Asks the RoninHub already running to show page; true when one answered.
bool showInRunning(const QString &page);
