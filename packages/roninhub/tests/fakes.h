#pragma once
#include "backends.h"
#include "commands.h"
#include "disks.h"
#include "notifier.h"
#include <QHash>
#include <QSet>
#include "job.h"
#include <QThread>
#include <QTimer>
#include <atomic>

// Fakes: jobs finish only when the test says so.
struct FakeFlatpak : IFlatpak {
    QList<InstalledFlatpak> installedList, updateList;
    QList<Job *> jobs;
    QStringList calls;
    Job *make(const QString &call) { calls << call; auto *j = new Job; jobs << j; return j; }
    QList<InstalledFlatpak> installedApps() const override { return installedList; }
    int updatesDelayMs = 0;  // a slow network
    QList<InstalledFlatpak> updates() const override
    {
        if (updatesDelayMs)
            QThread::msleep(updatesDelayMs);
        return updateList;
    }
    Job *install(const QString &ref, const QString &, const QString &, const QString &disk) override { return make("install " + ref + (disk.isEmpty() ? QString() : " on " + disk)); }
    QList<FlatpakAddon> addonList;
    QList<FlatpakAddon> addons(const InstalledFlatpak &, bool games) const override { return games ? addonList : QList<FlatpakAddon>{}; }
    mutable QStringList variables;   // "app NAME=value"
    QString appVariable(const QString &app, const QString &name) const override
    {
        for (const QString &v : std::as_const(variables))
            if (v.startsWith(app + " " + name + "="))
                return v.section('=', 1);
        return {};
    }
    void setAppVariable(const QString &app, const QString &name, const QString &value) override
    {
        variables.removeIf([&](const QString &v) { return v.startsWith(app + " " + name + "="); });
        if (!value.isEmpty())
            variables << app + " " + name + "=" + value;
    }
    QHash<QString, StoreDetails> detailsOf;   // by ref
    StoreDetails details(const QString &ref, const QString &) const override { return detailsOf.value(ref); }
    QList<EndOfLife> endOfLifeList;
    QList<EndOfLife> endOfLife() const override { return endOfLifeList; }
    AppsTarget target;
    AppsTarget appsTarget() const override { return target; }
    Job *remove(const QString &ref, const QString &) override { return make("remove " + ref); }
    Job *updateAll() override { return make("update-all"); }
    Job *update(const QString &ref, bool user, const QString &disk) override { return make(QStringLiteral("update ") + ref + (user ? " (user)" : "") + (disk.isEmpty() ? QString() : " on " + disk)); }
    Job *removeUnused() override { return make("remove-unused"); }
    Job *refreshAppstream() override { return make("refresh"); }
    Job *installBundle(const QString &path, const QString &) override { return make("install-bundle " + path); }
    Job *installRef(const QString &path, const QString &) override { return make("install-ref " + path); }
    QString installationPath() const override { return "/nonexistent"; }
};

struct FakeDebs : IDebs {
    QHash<QString, QString> installedList;
    QList<UpgradeInfo> upgradeList;
    QList<Job *> jobs;
    QStringList calls;
    bool stagedFlag = false;
    bool systemBusyFlag = false;  // the helper runs apt for another program
    bool systemAvailableFlag = true;  // false: no system bus at all
    bool systemAvailable() const override { return systemAvailableFlag; }
    bool systemBusy() const override { return systemBusyFlag; }
    Job *make(const QString &call) { calls << call; auto *j = new Job; jobs << j; return j; }
    Job *install(const QString &pkg, const QString &) override { return make("install " + pkg); }
    Job *remove(const QString &pkg, const QString &) override { return make("remove " + pkg); }
    Job *refresh() override { return make("refresh"); }
    QString upgradeError;
    QList<UpgradeInfo> upgrades(QString *error) override { *error = upgradeError; return upgradeError.isEmpty() ? upgradeList : QList<UpgradeInfo>{}; }
    Job *downloadUpgrades(const QStringList &packages) override { return make(packages.isEmpty() ? QStringLiteral("download") : "download " + packages.join(' ')); }
    // What apt says a choice of updates needs: the plan for "a b" is plans["a b"], else the choice itself.
    QHash<QString, QList<UpgradeInfo>> plans;
    QString planError;
    qint64 listsFetched = 0;
    qint64 listsFetchedAt() const override { return listsFetched; }
    QStringList planCalls;
    QList<UpgradeInfo> planUpgrades(const QStringList &packages, QString *error) override
    {
        planCalls << packages.join(' ');
        *error = planError;
        if (!planError.isEmpty())
            return {};
        if (plans.contains(packages.join(' ')))
            return plans.value(packages.join(' '));
        QList<UpgradeInfo> out;
        for (const auto &u : upgradeList)
            if (packages.contains(u.name))
                out << u;
        return out;
    }
    QStringList stagedNames;
    QStringList stagedPackages() const override { return stagedNames; }
    QHash<QString, QString> installed() const override { return installedList; }
    QHash<QString, PackageSize> sizes;
    mutable QAtomicInt sizesAsked;   // from worker threads
    std::atomic<bool> sizeSlow{false};   // a server that doesn't answer: 5 s at most
    PackageSize packageSize(const QString &pkg, const std::atomic<bool> &stop) const override
    {
        ++sizesAsked;
        for (int i = 0; i < 250 && sizeSlow && !stop; ++i)
            QThread::msleep(20);
        return sizes.value(pkg);
    }
    QHash<QString, QStringList> fileList;  // package -> the apt sources it added
    QHash<QString, QStringList> installedFromFiles() const override { return fileList; }
    QHash<QString, QStringList> addedList;
    QHash<QString, QStringList> addedPrograms() const override { return addedList; }
    QSet<QString> archList;
    QSet<QString> installedByArch() const override { return archList; }
    QList<SkippedSource> skipped;
    QList<SkippedSource> skippedSources() const override { return skipped; }
    QList<AptSource> sourcesList;
    QList<AptSource> externalSources() const override { return sourcesList; }
    Job *removeSource(const QString &file) override { return make("remove-source " + file); }
    Job *installFile(const QString &path, const QString &) override { return make("install-file " + path); }
    bool staged() const override { return stagedFlag || !stagedNames.isEmpty(); }
    Job *installDriver(const QString &flavour) override { return make("driver " + flavour); }
    QHash<QString, QString> candidates{{"roninos-nvidia", "1"}, {"roninos-nvidia-legacy", "1"}};
    QString candidate(const QString &package) const override { return candidates.value(package); }
    Job *setAutologin(bool on) override { return make(on ? "autologin on" : "autologin off"); }
    Job *restartToUpdate() override { return make("restart-to-update"); }
};


// The PC: what lspci says and the Secure Boot variable.
struct FakeMachine : IMachine {
    QString lspciText;
    bool secureBoot = false;
    QString nvidia;   // the loaded NVIDIA module's version
    QString lspci() override { return lspciText; }
    QByteArray secureBootVariable() override { return secureBoot ? QByteArray("\x06\x00\x00\x00\x01", 5) : QByteArray(); }
    QString nvidiaVersion() override { return nvidia; }
    QSet<QString> newThisBoot;   // packages installed since this boot
    bool installedThisBoot(const QString &package) override { return newThisBoot.contains(package); }
};

struct FakeFirmware : IFirmware {
    QList<FirmwareUpdate> list;
    bool readable = true, restart = false;
    std::atomic<int> reads{0}, refreshes{0};
    std::atomic<bool> slow{false};   // reading it takes until this is false again
    QStringList calls;
    QList<Job *> jobs;
    QList<FirmwareUpdate> updates(bool refresh, bool *ok) override
    {
        ++reads;
        refreshes += refresh;
        while (slow)
            QThread::msleep(5);
        *ok = readable;
        return readable ? list : QList<FirmwareUpdate>{};
    }
    Job *install(const FirmwareUpdate &u) override { calls << "install " + u.device; auto *j = new Job; jobs << j; return j; }
    bool restartNeeded() const override { return restart; }
};

struct FakeFiles : IFiles {
    QHash<QString, FileInfo> infos;
    QList<InstalledAppImage> images;
    QList<Job *> jobs;
    QStringList calls;
    Job *make(const QString &call) { calls << call; auto *j = new Job; jobs << j; return j; }
    std::atomic<int> inspectMs{0};  // how long reading a file takes, on its worker thread
    FileInfo inspect(const QString &path) override
    {
        QThread::msleep(inspectMs);
        FileInfo i = infos.value(path);
        i.path = path;
        return i;
    }
    QList<InstalledAppImage> appImages() const override { return images; }
    Job *addAppImage(const QString &path) override { return make("add " + path); }
    Job *removeAppImage(const QString &id) override { return make("remove " + id); }
    QStringList updatable;  // AppImages with a newer version
    int checkMs = 0;  // how long the update check takes, on its worker thread
    std::atomic<bool> cancelled{false};
    QStringList appImageUpdates() override
    {
        cancelled = false;
        for (int waited = 0; waited < checkMs && !cancelled; waited += 10)
            QThread::msleep(10);
        return updatable;
    }
    void cancelChecks() override { cancelled = true; }
    Job *updateAppImage(const QString &id) override { return make("update " + id); }
};

// Records every command; answers from `outputs`, keyed the same way as `calls`.
struct FakeCommands : ICommands {
    QStringList calls;
    QHash<QString, QString> outputs;
    QHash<QString, std::function<void()>> leaves;   // what a command does to the disk
    int exitCode = 0;
    int answersIn = 0;   // ms ask() takes to answer; past its time limit it is a -1, as with a program that hangs
    void ask(const QString &program, const QStringList &args, int timeoutMs, std::function<void(int, const QString &)> done) override
    {
        if (!answersIn)
            return ICommands::ask(program, args, timeoutMs, std::move(done));
        QString out;
        const int code = run(program, args, &out);
        const bool late = answersIn > timeoutMs;
        QTimer::singleShot(qMin(answersIn, timeoutMs), [late, code, out, done = std::move(done)] { done(late ? -1 : code, late ? QString() : out); });
    }
    int run(const QString &program, const QStringList &args, QString *out = nullptr) override
    {
        const QString call = program + QLatin1Char(' ') + args.join(QLatin1Char(' '));
        calls << call;
        if (const auto leave = leaves.value(call))
            leave();
        if (out)
            *out = outputs.value(call);
        return exitCode;
    }
};

// Records notifications; the test can press the action button.
struct FakeNotifier : INotifier {
    QStringList titles, bodies, labels;
    std::function<void()> action;
    void notify(const QString &title, const QString &body, const QString &label, std::function<void()> onAction) override
    {
        titles << title;
        bodies << body;
        labels << label;
        action = std::move(onAction);
    }
};

// RoninHub's helper, for disks.
struct FakeDiskHelper : IDiskHelper {
    QStringList calls;
    QList<Job *> jobs;
    Job *make(const QString &call) { calls << call; auto *j = new Job; jobs << j; return j; }
    Job *mountDisk(const QString &uuid) override { return make("mount " + uuid); }
    Job *unmountDisk(const QString &uuid) override { return make("unmount " + uuid); }
    Job *setDiskAtStart(const QString &uuid, bool on) override { return make("at-start " + uuid + (on ? " on" : " off")); }
    Job *setAppsDisk(const QString &uuid) override { return make("apps " + uuid); }
};
