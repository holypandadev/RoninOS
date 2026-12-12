#pragma once
class Hub;
class DesktopSettings;
class PcSettings;
// Makes `hub` the Hub singleton of `import RoninHub.Core`, with the This PC pages' DesktopSettings
// and PcSettings (made for the user's own home when null). Call before loading Main.
void registerHub(Hub *hub, DesktopSettings *desktop = nullptr, PcSettings *pc = nullptr);
