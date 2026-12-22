#pragma once
#include <QString>
#include <sys/types.h>

// What RoninHub's root helper does with disks. Each call takes a disk's UUID, reads the disks again
// itself and refuses the ones RoninOS uses, whatever the caller says. They block (a disk can take
// seconds to wake up), so the helper runs them on a thread of their own, one at a time.
namespace DiskJobs {

struct Result {
    bool ok = false;
    QString message;  // for the person, when it failed
};

// uid, gid: who asked; a Windows-format disk, which knows no owners, becomes theirs.
Result mount(const QString &uuid, uid_t uid, gid_t gid);
Result unmount(const QString &uuid);
// On mounts it too, so a disk that can't mount never gets into /etc/fstab.
Result setAtStart(const QString &uuid, bool on, uid_t uid, gid_t gid);
// Where new apps go; an empty uuid is the main disk.
Result setAppsDisk(const QString &uuid, uid_t uid, gid_t gid);

} // namespace DiskJobs
