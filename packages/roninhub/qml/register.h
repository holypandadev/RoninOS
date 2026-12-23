#pragma once
class Hub;
class DesktopSettings;
class PcSettings;
class DiskList;
class SystemInfo;
class Extras;
// Makes `hub` the Hub singleton of `import RoninHub.Core`, with the This PC pages' DesktopSettings,
// PcSettings, DiskList and SystemInfo (the real ones when null). Call before loading Main.
void registerHub(Hub *hub, DesktopSettings *desktop = nullptr, PcSettings *pc = nullptr, DiskList *disks = nullptr,
                 SystemInfo *system = nullptr, Extras *extras = nullptr);
