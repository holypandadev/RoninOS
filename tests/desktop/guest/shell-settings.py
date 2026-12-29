"""shell-settings.py JSON: puts those settings in the shell's file. Only with the session closed: the shell writes it too."""
import json
import sys

path = "/home/tester/.config/dms/settings.json"
settings, new = json.load(open(path)), json.loads(sys.argv[1])
settings.update(new)
with open(path, "w") as f:
    json.dump(settings, f, indent=2)
print("written", {k: json.load(open(path)).get(k) for k in new} == new)
