"""Puts the CPU widget on the right of the bar: a click on it opens the system monitor."""
import json
path = "/home/tester/.config/dms/settings.json"
settings, added = json.load(open(path)), 0
for bar in settings["barConfigs"]:
    widgets = bar.setdefault("rightWidgets", [])
    if not any((w if isinstance(w, str) else w.get("id")) == "sysmon" for w in widgets):
        widgets.insert(0, {"id": "sysmon", "enabled": True, "popout": "processes",
                           "metrics": [{"device": "cpu", "vals": ["usage"]}]})
        added += 1
json.dump(settings, open(path, "w"), indent=2)
print("CPU-WIDGET added to", added)
