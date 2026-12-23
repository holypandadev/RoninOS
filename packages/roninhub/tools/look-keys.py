#!/usr/bin/env python3
"""Build the "keys" of RoninHub looks from whole Dux Shell settings.json files.

  look-keys.py default-settings.json id=look-settings.json [id=...] > keys.json

Prints {"default": keys, id: keys, ...}. Every look gets the same keys, the ones any look changes
against the default, so switching looks never leaves a key of the previous one behind:
- a bar or dock that differs is set whole, by its id ("barConfigs/default", "dockConfigs/dock");
- any other top-level key whole; a key a file doesn't have is null (RoninHub removes it and
  Dux Shell uses its own default).
Per-user keys (wallpaper, lock, notifications, weather, backups) are left out.
"""
import json, sys

SKIP = ("wallpaper", "Wallpaper", "LockTimeout", "lockTimeout", "notification", "Notification",
        "weather", "Weather", "Backups",
        "popupTransparency")   # the opacity is the person's (Settings > Theme): a look leaves it as it is
BY_ID = ("barConfigs", "dockConfigs")


def paths(settings):
    out = {}
    for k, v in settings.items():
        if any(s in k for s in SKIP):
            continue
        if k in BY_ID and isinstance(v, list):
            for e in v:
                out[k + "/" + e["id"]] = e
        else:
            out[k] = v
    return out


default = paths(json.load(open(sys.argv[1])))
looks = {}
for arg in sys.argv[2:]:
    lid, path = arg.split("=", 1)
    looks[lid] = paths(json.load(open(path)))
changed = sorted({k for l in looks.values() for k in set(l) | set(default) if l.get(k) != default.get(k)})
out = {"default": {k: default.get(k) for k in changed}}
for lid, l in looks.items():
    out[lid] = {k: l.get(k) for k in changed}
json.dump(out, sys.stdout, indent=2, sort_keys=True)
print()
