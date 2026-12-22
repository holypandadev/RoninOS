#pragma once
#include "backends.h"
#include "hub.h"

// The catalogue from where RoninOS keeps it: the RoninOS repo's lists and the Flatpak
// installation's AppStream data (paths movable with the RONINHUB_* variables, for tests).
Hub::Loader defaultLoader(IFlatpak *flatpak);

// This PC: lspci, Secure Boot, the NVIDIA module. The caller deletes it.
IMachine *makeLocalMachine();

// A Hub with the real backends: libflatpak and RoninHub's root helper.
Hub *makeHub(QObject *parent = nullptr);
void sayOfflineResult(Hub *hub, bool background);
