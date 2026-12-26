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
    bool eventFilter(QObject *watched, QEvent *event) override;

signals:
    void fileOpened(const QString &path);  // not on the bus
    void updatesFound();                   // nor this: the Updates page, in view, may be behind

public Q_SLOTS:
    void Show(const QString &page, const QString &activationToken);
    void OpenFile(const QString &path, const QString &activationToken);  // a full path; shows its page
    // The timer's check found updates: true when the Updates page is in view, which shows them (no notice).
    bool UpdatesFound();

private Q_SLOTS:
    void look();  // the Updates page may have come into view, or gone

private:
    void bringForward(const QString &activationToken);
    bool updatesInView() const;

    QWindow *m_window;
    bool m_listening = false;
    bool m_updatesInView = false;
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
