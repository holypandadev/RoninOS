#pragma once
#include <QDateTime>
#include <QJsonArray>
#include <QJsonObject>
#include <QObject>
#include <QSet>
#include <QVariantList>
#include <functional>

class DesktopSettings;
class QNetworkAccessManager;
struct ICommands;

// Reads "plugins" or "themes" from the registry; empty when it can't.
using ExtrasFetch = std::function<void(const QString &what, std::function<void(const QByteArray &)> done)>;
ExtrasFetch registryFetch(QObject *parent);

// The system's packages: what is installed, and installing or removing some (after what RoninHub is doing).
struct ExtrasPackages {
    std::function<QSet<QString>()> installed;
    std::function<void(const QStringList &packages, std::function<void(bool ok)> done)> install;
    std::function<QSet<QString>()> removable;   // the ones that came with a plugin and can go with it
    std::function<void(const QStringList &packages, std::function<void(const QStringList &gone)> done)> remove;
    std::function<bool()> cancelled = {};       // the one that just ended was taken back by the person
};

// Plugins & Themes: what Dux Shell's public registry has for this RoninOS, and what is installed.
// A plugin comes with the programs it needs and shows at once in the bar, the control centre or the desktop.
// Plugins go through Dux Shell's own command and themes to its themes folder, so its Settings
// shows the same ones.
class Extras : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString state READ state NOTIFY changed)            // "" (not asked yet), loading, ready, error
    Q_PROPERTY(QVariantList plugins READ plugins NOTIFY changed)
    Q_PROPERTY(QVariantList themes READ themes NOTIFY changed)
    Q_PROPERTY(bool agreed READ agreed NOTIFY changed)              // the warning about others' plugins was read once
    Q_PROPERTY(bool removing READ removing NOTIFY workingChanged)   // that job takes it out
    Q_PROPERTY(QString working READ working NOTIFY workingChanged)  // the id a plugin job runs for
public:
    Extras(ICommands *cmd, DesktopSettings *desktop, const QString &home, const QString &cacheDir, ExtrasFetch fetch, QObject *parent = nullptr);

    ~Extras() override;   // a theme on its way out goes now

    QString state() const { return m_state; }
    QVariantList plugins() const { return m_plugins; }
    QVariantList themes() const { return m_themes; }
    QString working() const { return m_working; }
    bool removing() const { return m_removing; }
    bool agreed() const;
    void setPackages(ExtrasPackages p) { m_packages = std::move(p); }

    Q_INVOKABLE void refresh();   // when the page opens: what was read last at once, then the registry
    Q_INVOKABLE void retry();
    void look();                  // what is installed changed, by RoninHub or not
    Q_INVOKABLE void agree();
    Q_INVOKABLE void installPlugin(const QString &id);
    Q_INVOKABLE void removePlugin(const QString &id);
    Q_INVOKABLE void setPluginOn(const QString &id, bool on);
    Q_INVOKABLE void useTheme(const QString &id);      // installs it first when it isn't
    Q_INVOKABLE void removeTheme(const QString &id);

    // Whether a registry entry runs on RoninOS: Hyprland, Debian, this shell's version, not broken.
    static bool fits(const QJsonObject &plugin, const QString &shellVersion);
    void setRetryDelay(int ms) { m_retryDelay = ms; }
    void setLetGoDelay(int ms) { m_letGoDelay = ms; }

signals:
    void changed();
    void workingChanged();
    void failed(const QString &message);
    void done(const QString &message);

private:
    void fetch();
    bool read(const QString &what, const QByteArray &json);
    void rebuild();
    void deleteTheme(const QString &id, const QString &name);
    bool themeInUse(const QString &id) const;       // by the desktop's settings as they are now
    bool deleteThemeFolder(const QString &id) const;
    QSet<QString> m_leaving;       // themes the desktop is letting go of
    int m_letGoDelay = 2000;
    void setWorking(const QString &id, bool removing = false);
    bool m_removing = false;
    void fetchPlugin(const QString &id);
    void place(const QString &id, bool here);
    void checkOn(const QString &id, int triesLeft);
    void turnOn(const QString &id, int triesLeft);
    void shell(const QStringList &call, std::function<void(int, const QString &)> done);
    QVariantMap plugin(const QString &id) const;
    QString dms(const QString &file) const { return m_home + QStringLiteral("/.config/dms/") + file; }

    ICommands *m_cmd;
    DesktopSettings *m_desktop;
    QString m_home, m_cacheDir, m_state, m_working, m_shellVersion;
    ExtrasFetch m_fetch;
    ExtrasPackages m_packages;
    QStringList m_brought;       // programs added for the plugin being installed
    QJsonArray m_registry, m_themeRegistry;
    QVariantList m_plugins, m_themes;
    QDateTime m_read;
    int m_pending = 0;
    int m_retryDelay = 700;
};
