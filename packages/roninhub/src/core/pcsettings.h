#pragma once
#include <QObject>
#include <QStringList>
#include <QVariantList>

struct ICommands;
struct IDebs;

// The Settings page: apps that open when the PC starts, default apps, log in and lock.
class PcSettings : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QVariantList startupApps READ startupApps NOTIFY changed)
    Q_PROPERTY(QVariantList installed READ installed NOTIFY changed)
    Q_PROPERTY(QVariantList defaultApps READ defaultApps NOTIFY changed)
    Q_PROPERTY(bool notifyUpdates READ notifyUpdates WRITE setNotifyUpdates NOTIFY changed)
    Q_PROPERTY(int lockMinutes READ lockMinutes WRITE setLockMinutes NOTIFY changed)
    Q_PROPERTY(bool autologin READ autologin WRITE setAutologin NOTIFY changed)
public:
    PcSettings(ICommands *cmd, const QString &home, const QStringList &dataDirs, QObject *parent = nullptr);

    QVariantList startupApps() const;
    QVariantList installed() const;
    QVariantList defaultApps() const;
    // Where the system's mimeapps.list and xdg-terminals.list live (default /etc/xdg); tests change it.
    void setSystemConfigDirs(const QStringList &dirs) { m_systemConfigDirs = dirs; }
    // greetd's config and the user it should log in; tests change them.
    void setGreetdConfig(const QString &path, const QString &user) { m_greetd = path; m_user = user; }
    void setDebs(IDebs *debs) { m_debs = debs; }

    bool notifyUpdates() const;
    void setNotifyUpdates(bool on);
    int lockMinutes() const;  // 0: never
    void setLockMinutes(int minutes);  // 0, 1, 5, 10, 15 or 30
    bool autologin() const;
    void setAutologin(bool on);

    Q_INVOKABLE void refresh();  // apps and settings as they are now; changed() only when one differs
    Q_INVOKABLE void addStartupApp(const QString &id);
    Q_INVOKABLE void setStartupEnabled(const QString &id, bool on);
    Q_INVOKABLE void setDefaultApp(const QString &category, const QString &id);
    Q_INVOKABLE void openSystemSettings();

signals:
    void changed();
    void failed(const QString &message);

private:
    QString autostartDir() const;
    QString userConfig(const QString &file) const;
    QStringList mimeLists() const;
    QString dmsSettings() const;

    ICommands *m_cmd;
    QString m_home;
    QStringList m_dataDirs;
    QStringList m_systemConfigDirs{QStringLiteral("/etc/xdg")};
    QString m_greetd = QStringLiteral("/etc/greetd/config.toml");
    QString m_user = qEnvironmentVariable("USER");
    IDebs *m_debs = nullptr;
    QVariantList m_shown;
};
