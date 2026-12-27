#include "appentry.h"

const AppPackage *AppEntry::package(AppPackage::Kind kind) const
{
    for (const auto &p : packages)
        if (p.kind == kind)
            return &p;
    return nullptr;
}

const AppPackage *AppEntry::preferred() const
{
    const AppPackage *installed = nullptr;
    int installedCount = 0;
    for (const auto &p : packages)
        if (p.installed) {
            installed = &p;
            ++installedCount;
        }
    if (installedCount == 1)
        return installed;
    // its maker's own .deb (Steam from Valve) comes before the Flatpak (owner, 23 Dec), but never one
    // with something to know first: a click on Discover's Install shows no page (AnyDesk, owner 27 Dec)
    if (auto *deb = package(AppPackage::Deb); deb && !deb->vendor.isEmpty() && deb->notice.isEmpty())
        return deb;
    if (auto *fp = package(AppPackage::Flatpak))
        return fp;
    return package(AppPackage::Deb);
}
