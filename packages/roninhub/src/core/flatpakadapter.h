#pragma once
#include "backends.h"

// The real IFlatpak.
class FlatpakAdapter : public IFlatpak
{
public:
    FlatpakAdapter() : m_backend(new FlatpakBackend) {}
    ~FlatpakAdapter() override { delete m_backend; }
    QString installationPath() const override { return m_backend->installationPath(); }
    QList<InstalledFlatpak> installedApps() const override { return m_backend->installedApps(); }
    QList<InstalledFlatpak> updates() const override { return m_backend->updates(); }
    Job *install(const QString &ref, const QString &remote, const QString &name, const QString &disk) override { return m_backend->install(ref, remote, name, disk); }
    QString appVariable(const QString &appId, const QString &name) const override { return m_backend->appVariable(appId, name); }
    void setAppVariable(const QString &appId, const QString &name, const QString &value) override { m_backend->setAppVariable(appId, name, value); }
    QList<FlatpakAddon> addons(const InstalledFlatpak &app, bool games) const override { return m_backend->addons(app, games); }
    StoreDetails details(const QString &ref, const QString &remote) const override { return m_backend->details(ref, remote); }
    QList<EndOfLife> endOfLife() const override { return m_backend->endOfLife(); }
    AppsTarget appsTarget() const override { return m_backend->appsTarget(); }
    Job *remove(const QString &ref, const QString &name) override { return m_backend->remove(ref, name); }
    Job *updateAll() override { return m_backend->updateAll(); }
    Job *update(const QString &ref, bool user, const QString &disk) override { return m_backend->update(ref, user, disk); }
    Job *removeUnused() override { return m_backend->removeUnused(); }
    Job *refreshAppstream() override { return m_backend->refreshAppstream(); }
    Job *installBundle(const QString &path, const QString &name) override { return m_backend->installBundle(path, name); }
    Job *installRef(const QString &path, const QString &name) override { return m_backend->installRef(path, name); }

private:
    FlatpakBackend *m_backend;
};
