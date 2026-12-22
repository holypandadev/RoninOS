#pragma once
#include <QHash>
#include <QObject>
#include <QVariantList>
#include <functional>

#include "disks.h"

struct ICommands;

// The Disks page, and "Install new apps on" in Settings.
class DiskList : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QVariantList system READ system NOTIFY changed)      // RoninOS's own
    Q_PROPERTY(QVariantList others READ others NOTIFY changed)
    Q_PROPERTY(bool loaded READ loaded NOTIFY changed)
    // [{id, name, detail, enabled}]: where new apps can go; id "" is the main disk
    Q_PROPERTY(QVariantList appsChoices READ appsChoices NOTIFY changed)
    Q_PROPERTY(QString appsDisk READ appsDisk NOTIFY changed)
    Q_PROPERTY(QString working READ working NOTIFY changed)  // the disk being changed ("main" for the main one), or empty
public:
    using Reader = std::function<QList<Disk>(bool *ok)>;
    // reader runs off the UI thread: a disk that is asleep or broken can take seconds to answer
    DiskList(IDiskHelper *helper, ICommands *cmd, Reader reader = readDisks, QObject *parent = nullptr);
    ~DiskList() override;

    QVariantList system() const { return m_system; }
    QVariantList others() const { return m_others; }
    QVariantList appsChoices() const { return m_choices; }
    QString appsDisk() const { return m_appsDisk; }
    bool loaded() const { return m_loaded; }
    QString working() const { return m_working; }

    Q_INVOKABLE void refresh();
    Q_INVOKABLE void mount(const QString &uuid);
    Q_INVOKABLE void unmount(const QString &uuid);
    Q_INVOKABLE void setAtStart(const QString &uuid, bool on);
    Q_INVOKABLE void setAppsDisk(const QString &uuid);
    Q_INVOKABLE void openDisksApp();

signals:
    void changed();
    void failed(const QString &message);
    void done(const QString &message);
    void appsMoved();  // a disk with apps came or went, or new apps go elsewhere

private:
    void run(const QString &uuid, Job *job, const QString &success, bool keepProblem);
    void rebuild();
    QString nameOf(const QString &uuid) const;

    IDiskHelper *m_helper;
    ICommands *m_cmd;
    Reader m_reader;
    QList<Disk> m_disks;
    QHash<QString, QString> m_problems;  // why the last Mount failed, until it works
    QVariantList m_system, m_others, m_choices;
    QString m_appsDisk, m_working;
    QStringList m_appsMounted;
    bool m_loaded = false, m_reading = false, m_again = false, m_readOnce = false;
};
