#pragma once
class Hub;
class DesktopSettings;
class PcSettings;
class DiskList;
// Makes `hub` the Hub singleton of `import RoninHub.Core`, with the This PC pages' DesktopSettings,
// PcSettings and DiskList (the real ones when null). Call before loading Main.
void registerHub(Hub *hub, DesktopSettings *desktop = nullptr, PcSettings *pc = nullptr, DiskList *disks = nullptr);
