#pragma once
#include <QJsonObject>
#include <QObject>
#include <QVariantList>

class QFileSystemWatcher;
struct ICommands;

// The Desktop page: one-click looks (Dux Shell settings), light/dark, the window switches.
class DesktopSettings : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QVariantList looks READ looks NOTIFY changed)
    Q_PROPERTY(QVariantList themes READ themes NOTIFY changed)
    Q_PROPERTY(QString mode READ mode NOTIFY changed)
    Q_PROPERTY(QVariantMap modeImages READ modeImages CONSTANT)  // "dark"/"light" -> screenshot URL, or empty
    Q_PROPERTY(bool snapAssist READ snapAssist WRITE setSnapAssist NOTIFY changed)
    Q_PROPERTY(bool dynamicTiling READ dynamicTiling WRITE setDynamicTiling NOTIFY changed)
    Q_PROPERTY(bool seeThrough READ seeThrough WRITE setSeeThrough NOTIFY changed)
    Q_PROPERTY(bool animations READ animations WRITE setAnimations NOTIFY changed)
public:
    DesktopSettings(ICommands *cmd, const QString &looksDir, const QString &home, QObject *parent = nullptr);

    QVariantList looks() const;
    QVariantList themes() const;
    void setThemesDir(const QString &dir);
    QString mode() const;
    QVariantMap modeImages() const;
    bool snapAssist() const;
    bool dynamicTiling() const;
    bool seeThrough() const;
    bool animations() const;
    void setSnapAssist(bool on);
    void setDynamicTiling(bool on);
    void setSeeThrough(bool on);
    void setAnimations(bool on);

    Q_INVOKABLE void applyLook(const QString &id);
    Q_INVOKABLE void applyTheme(const QString &id);
    Q_INVOKABLE void setMode(const QString &mode);
    Q_INVOKABLE void openAdvanced();
    Q_INVOKABLE void refresh();
    Q_INVOKABLE void resetToDefault();

signals:
    void failed(const QString &message);
    void changed();

private:
    struct Look { QString id, name, summary; QJsonObject keys; int order = 100; };
    QList<Look> readLooks() const;
    struct Theme { QString id, name, summary, summaryLight, file; int order = 100; };
    QString screenshot(const QString &dir) const;
    QList<Theme> readThemes() const;
    QList<Theme> m_themes;
    QString m_themesDir;
    QString settingsPath() const;
    QString sessionPath() const;
    QString flagPath(const QString &name) const;
    QString userLuaPath() const;
    void writeUserLua(bool seeThrough, bool animations);
    void watchSession();
    void followSessionMode();   // the shell switched light/dark itself: follow it

    ICommands *m_cmd;
    QList<Look> m_looks;
    QString m_looksDir, m_home, m_mode;
    QFileSystemWatcher *m_sessionWatch = nullptr;
};
