#pragma once
#include <QJsonObject>
#include <QObject>
#include <QTimer>
#include <QVariantList>

struct ICommands;

// The Desktop page: one-click looks (Dux Shell settings), light/dark, the window switches.
class DesktopSettings : public QObject
{
    Q_OBJECT
    // RoninOS's own desktop, with its shell running: what these settings (and plugins and themes) are for.
    Q_PROPERTY(bool here READ here NOTIFY hereChanged)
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

    bool here() const { return m_here; }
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
    Q_INVOKABLE void lookForShell();   // is it still there? doesn't wait for the answer
    Q_INVOKABLE void resetToDefault();

signals:
    void failed(const QString &message);
    void changed();
    void hereChanged();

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
    void setGtkMode();
    void shellAnswered(bool yes);
    void writeUserLua(bool seeThrough, bool animations);
    void followSessionMode();   // light/dark as the shell saved it
    void followSettings();      // a look or a theme changed in the shell's own Settings

    ICommands *m_cmd;
    QList<Look> m_looks;
    QString m_looksDir, m_home, m_mode;
    const bool m_ours;          // the session is RoninOS's: another desktop's is never asked for the shell
    bool m_here = false;
    int m_silent = 0;           // times in a row the shell didn't answer
    QTimer m_again;             // asks again while it is silent: one that is starting again is back in a few seconds
    QTimer m_switching;         // runs after a switch asked for here, until the shell has surely saved it
    QVariantList m_cards;       // the looks and themes last shown
};
