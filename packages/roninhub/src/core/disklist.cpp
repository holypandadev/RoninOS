#include "disklist.h"

#include <QFutureWatcher>
#include <QtConcurrentRun>

#include "appsdisks.h"
#include "commands.h"
#include "job.h"

namespace {
// "1.6 TB", "500 GB", "64 MB", as disks are sold.
QString sizeText(qint64 bytes)
{
    const auto one = [](double v) {
        const QString s = QString::number(v, 'f', 1);
        return s.endsWith(QLatin1String(".0")) ? s.chopped(2) : s;
    };
    if (bytes >= 999500000000LL)
        return one(bytes / 1e12) + QStringLiteral(" TB");
    if (bytes >= 1000000000LL)
        return QString::number(qRound64(bytes / 1e9)) + QStringLiteral(" GB");
    return QString::number(qRound64(bytes / 1e6)) + QStringLiteral(" MB");
}
} // namespace

DiskList::DiskList(IDiskHelper *helper, ICommands *cmd, Reader reader, QObject *parent)
    : QObject(parent), m_helper(helper), m_cmd(cmd), m_reader(std::move(reader))
{
    m_appsDisk = chosenAppsDisk();
    rebuild();
}

DiskList::~DiskList() = default;

QString DiskList::nameOf(const QString &uuid) const
{
    for (const Disk &d : m_disks)
        if (d.uuid == uuid)
            return d.name;
    return {};
}

void DiskList::refresh()
{
    if (m_reading) {
        m_again = true;
        return;
    }
    m_reading = true;
    struct Read {
        QList<Disk> disks;
        bool ok = false;
    };
    auto *watcher = new QFutureWatcher<Read>(this);
    connect(watcher, &QFutureWatcher<Read>::finished, this, [this, watcher] {
        const Read r = watcher->result();
        watcher->deleteLater();
        m_reading = false;
        const QString chosen = chosenAppsDisk();
        if (!m_loaded || (r.ok && r.disks != m_disks) || chosen != m_appsDisk) {
            m_loaded = true;
            if (r.ok)
                m_disks = r.disks;
            m_appsDisk = chosen;
            rebuild();
            emit changed();
        }
        QStringList mounted;
        for (const AppsDisk &a : appsDisks())
            if (a.ready())
                mounted << a.uuid;
        const bool moved = m_readOnce && mounted != m_appsMounted;
        m_readOnce = true;
        m_appsMounted = mounted;
        if (moved)
            emit appsMoved();
        if (m_again) {
            m_again = false;
            refresh();
        }
    });
    watcher->setFuture(QtConcurrent::run([reader = m_reader] {
        Read r;
        r.disks = reader(&r.ok);
        return r;
    }));
}

void DiskList::rebuild()
{
    m_system.clear();
    m_others.clear();
    m_choices.clear();
    QHash<QString, int> apps;
    for (const AppsDisk &a : appsDisks())
        if (a.ready())
            apps.insert(a.uuid, int(appsIn(a.path).size()));
    QVariantList choices;
    qint64 mainFree = -1;
    for (const Disk &d : std::as_const(m_disks)) {
        const bool mounted = !d.mountPoint.isEmpty();
        if (mounted)
            m_problems.remove(d.uuid);
        if (d.system) {
            if (d.mountPoint == QLatin1String("/"))
                mainFree = d.free;
            m_system << QVariantMap{{QStringLiteral("uuid"), d.uuid}, {QStringLiteral("name"), d.name},
                                    {QStringLiteral("detail"), (d.free >= 0 ? QStringLiteral("%1 free of %2").arg(sizeText(d.free), sizeText(d.size)) : sizeText(d.size))
                                                                   + QStringLiteral(" · RoninOS uses this disk")},
                                    {QStringLiteral("used"), d.free >= 0 && d.size > 0 ? 1.0 - double(d.free) / double(d.size) : -1.0}};
            continue;
        }
        const bool forApps = d.uuid == m_appsDisk;
        QString detail, problem = m_problems.value(d.uuid);
        if (d.missing)
            detail = QStringLiteral("Not connected");
        else if (d.encrypted)
            detail = QStringLiteral("%1 · Encrypted. Unlock it in the Disks app.").arg(sizeText(d.size));
        else if (!mounted)
            detail = QStringLiteral("%1 · Not mounted").arg(sizeText(d.size));
        else
            detail = d.free >= 0 ? QStringLiteral("%1 free of %2").arg(sizeText(d.free), sizeText(d.size)) : sizeText(d.size);
        if (d.managed)
            detail += QStringLiteral(" · Set up in /etc/fstab");
        if (forApps)
            detail += QStringLiteral(" · New apps go here");
        if (mounted && d.readOnly && !d.managed)   // ntfs-3g's way when Windows left it open, or the kernel's after an error
            problem = d.fstype == QLatin1String("ntfs")
                ? QStringLiteral("You can open its files but not change them: Windows didn't shut down fully. Start Windows and choose Restart.")
                : QStringLiteral("You can open its files but not change them. The Disks app can check it.");
        m_others << QVariantMap{
            {QStringLiteral("uuid"), d.uuid},
            {QStringLiteral("name"), d.name},
            {QStringLiteral("detail"), detail},
            {QStringLiteral("problem"), problem},
            {QStringLiteral("used"), mounted && d.free >= 0 && d.size > 0 ? 1.0 - double(d.free) / double(d.size) : -1.0},
            {QStringLiteral("mounted"), mounted},
            {QStringLiteral("encrypted"), d.encrypted},
            {QStringLiteral("atStart"), d.atStart},
            {QStringLiteral("canStart"), d.changeable() && !d.unlocked && (!d.missing || d.atStart)},
            {QStringLiteral("canMount"), d.changeable() && !d.missing},
            {QStringLiteral("forApps"), forApps},
            {QStringLiteral("apps"), apps.value(d.uuid)},
        };
        if (d.managed || d.encrypted)
            continue;
        const bool can = d.holdsApps() && !d.unlocked && (!d.missing || forApps) && !(mounted && d.readOnly);
        QString why;
        if (d.missing)
            why = QStringLiteral("Not connected");
        else if (!d.holdsApps())
            why = QStringLiteral("Can't hold apps: it uses a Windows format");
        else if (d.unlocked)
            why = QStringLiteral("Can't hold apps: it is encrypted");
        else if (mounted && d.readOnly)
            why = QStringLiteral("Can't hold apps: nothing can be written on it");
        else if (d.free >= 0)
            why = QStringLiteral("%1 free").arg(sizeText(d.free));
        else
            why = sizeText(d.size);
        choices << QVariantMap{{QStringLiteral("id"), d.uuid}, {QStringLiteral("name"), d.name}, {QStringLiteral("detail"), why}, {QStringLiteral("enabled"), can}};
    }
    m_choices << QVariantMap{{QStringLiteral("id"), QString()}, {QStringLiteral("name"), QStringLiteral("This PC's main disk")},
                             {QStringLiteral("detail"), mainFree >= 0 ? QStringLiteral("%1 free").arg(sizeText(mainFree)) : QString()},
                             {QStringLiteral("enabled"), true}};
    m_choices += choices;
}

// Follows one change to its end; one at a time.
void DiskList::run(const QString &uuid, Job *job, const QString &success, bool keepProblem)
{
    m_working = uuid.isEmpty() ? QStringLiteral("main") : uuid;
    emit changed();
    connect(job, &Job::finished, this, [this, uuid, job, success, keepProblem](bool ok, const QString &message) {
        job->deleteLater();
        m_working.clear();
        if (ok)
            m_problems.remove(uuid);
        else if (keepProblem && job->refusal().isEmpty())
            m_problems.insert(uuid, message);
        rebuild();
        emit changed();   // a switch goes back when the change didn't happen
        if (!ok)
            emit failed(message);
        else if (!success.isEmpty())
            emit done(success);
        refresh();
    });
}

void DiskList::mount(const QString &uuid)
{
    if (m_working.isEmpty())
        run(uuid, m_helper->mountDisk(uuid), {}, true);
}
void DiskList::unmount(const QString &uuid)
{
    if (m_working.isEmpty())
        run(uuid, m_helper->unmountDisk(uuid), QStringLiteral("%1 is unmounted").arg(nameOf(uuid)), false);
}
void DiskList::setAtStart(const QString &uuid, bool on)
{
    if (m_working.isEmpty())
        run(uuid, m_helper->setDiskAtStart(uuid, on),
            on ? QStringLiteral("%1 mounts when the PC starts").arg(nameOf(uuid)) : QStringLiteral("%1 no longer mounts when the PC starts").arg(nameOf(uuid)), on);
}
void DiskList::setAppsDisk(const QString &uuid)
{
    if (!m_working.isEmpty() || uuid == m_appsDisk)
        return;
    run(uuid, m_helper->setAppsDisk(uuid),
        uuid.isEmpty() ? QStringLiteral("New apps go to the main disk") : QStringLiteral("New apps go to %1").arg(nameOf(uuid)), false);
}
void DiskList::openDisksApp()
{
    m_cmd->start(QStringLiteral("gio"), {QStringLiteral("launch"), QStringLiteral("/usr/share/applications/org.gnome.DiskUtility.desktop")}, [this](int code) {
        if (code != 0)
            emit failed(QStringLiteral("Couldn't open the Disks app. It may have been removed."));
    });
}
