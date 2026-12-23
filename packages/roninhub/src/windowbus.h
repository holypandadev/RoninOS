#pragma once
#include <QObject>
#include <QString>

class QWindow;

// org.roninos.Hub on the session bus: whoever has the name has the one window. A second launch
// (`roninhub --page updates`, a double-clicked .deb) hands it its page or file and brings it forward.
class WindowBus : public QObject
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.roninos.Hub")
    Q_PROPERTY(QString Page READ page WRITE setPage)
public:
    explicit WindowBus(QWindow *window);
    QString page() const;
    void setPage(const QString &page);  // pages a launch may ask for; others are ignored
    bool listen();  // from here on, takes what other launches hand over

signals:
    void fileOpened(const QString &path);  // not on the bus

public Q_SLOTS:
    void Show(const QString &page, const QString &activationToken);
    void OpenFile(const QString &path, const QString &activationToken);  // a full path; shows its page

private:
    void bringForward(const QString &activationToken);

    QWindow *m_window;
};

// Puts the window in front, back from minimized or hidden, at the size it has.
void bringForward(QWindow *window);
// The pages `--page` takes: discover, library, updates, desktop, drivers, disks, settings, about.
bool isLaunchPage(const QString &page);
// The value after --page, or empty.
QString pageArgument(const QStringList &args);
// True when this launch is the one with the window: it has the name now. False when a RoninHub already
// running took the page or, when there is one, the file; also one still starting.
bool claimWindow(const QString &page, const QString &file);
// Closing: a launch from here on opens a window of its own.
void releaseWindow();
