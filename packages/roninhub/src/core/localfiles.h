#pragma once
#include "backends.h"

class FlatpakBackend;

// The real IFiles: reads .debs with dpkg-deb and a simulated apt install (as the user, nothing
// changes), Flatpak files through libflatpak, AppImages through unsquashfs.
class LocalFiles : public IFiles
{
public:
    LocalFiles();
    ~LocalFiles() override;
    FileInfo inspect(const QString &path) override;
    QList<InstalledAppImage> appImages() const override;
    Job *addAppImage(const QString &path) override;
    Job *removeAppImage(const QString &id) override;
    QStringList appImageUpdates() override;
    Job *updateAppImage(const QString &id) override;
    void cancelChecks() override;

private:
    FlatpakBackend *m_flatpak;
};

FileInfo inspectDeb(const QString &path, int timeoutMs = 120000);
