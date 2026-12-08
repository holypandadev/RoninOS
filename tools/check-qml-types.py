#!/usr/bin/env python3
"""List QML types the RoninDE shell uses that neither the shell nor the installed Qt/Quickshell provide.

    tools/check-qml-types.py <shell config dir> [<qml import dir>]   (default /usr/lib/x86_64-linux-gnu/qt6/qml)

A type counts as used when a QML file declares an object of it ("Name {" or "Name on prop {"), and as
provided when it is a .qml file or inline component of the shell, or an export of an installed QML
module (its *.qmltypes, or a qmldir type line). Prints "<type>  <first file that uses it>" per missing
type and exits 1 when any is missing. Left out: upstream's tests/, and the optional MpvWallpaper and
SandTransition plugins (Settings probes for them).
"""
import os, re, sys

shell = sys.argv[1]
qmldirs = sys.argv[2] if len(sys.argv) > 2 else "/usr/lib/x86_64-linux-gnu/qt6/qml"
OPTIONAL = {"MpvWallpaper", "SandTransition"}
# Upstream leftovers, never loaded: modules/waffle/actionCenter/toggles/WNetworkToggle.qml (nothing uses it)
# declares an ActionCenterToggle that no file defines.
UNUSED_FILES = {"ii/modules/waffle/actionCenter/toggles/WNetworkToggle.qml"}

provided = set()
for root, dirs, files in os.walk(qmldirs):
    for f in files:
        p = os.path.join(root, f)
        if f.endswith(".qmltypes"):
            text = open(p, errors="replace").read()
            for m in re.finditer(r'exports:\s*\[([^\]]*)\]', text):
                for e in re.findall(r'"[^"/]+/([A-Za-z_][A-Za-z0-9_]*) [0-9.]+"', m.group(1)):
                    provided.add(e)
            if "Component" not in text:
                # An empty type list (e.g. KDE's syntaxhighlighting): the plugin registers its types at
                # run time, so take the names its libraries hold.
                for so in [x for x in files if x.endswith(".so")]:
                    data = open(os.path.join(root, so), "rb").read()
                    provided.update(w.decode() for w in re.findall(rb'(?<![A-Za-z0-9_])[A-Z][A-Za-z0-9_]{2,}(?=\x00)', data))
        elif f == "qmldir":
            for line in open(p, errors="replace"):
                m = re.match(r'\s*(?:singleton\s+)?([A-Z][A-Za-z0-9_]*)\s+[0-9.]+\s+\S+\.qml', line)
                if m:
                    provided.add(m.group(1))

used = {}
for root, dirs, files in os.walk(shell):
    dirs[:] = [d for d in dirs if d != "tests"]
    for f in files:
        if not f.endswith(".qml"):
            continue
        provided.add(f[:-4])
        if os.path.relpath(os.path.join(root, f), shell) in UNUSED_FILES:
            continue
        text = open(os.path.join(root, f), errors="replace").read()
        if re.search(r'^\s*import\s+(MpvWallpaper|SandTransition)\b', text, re.M):
            continue
        provided.update(re.findall(r'^\s*component\s+([A-Z][A-Za-z0-9_]*)\s*:', text, re.M))
        text = re.sub(r'//[^\n]*|/\*.*?\*/', '', text, flags=re.S)
        # (a name needs a lower-case letter: all-caps words are text in JavaScript strings, like END)
        for t in re.findall(r'^\s*([A-Z][A-Za-z0-9_]*[a-z][A-Za-z0-9_]*)(?:\s+on\s+[a-z][A-Za-z0-9_.]*)?\s*\{', text, re.M):
            used.setdefault(t, os.path.relpath(os.path.join(root, f), shell))

missing = sorted(t for t in used if t not in provided and t not in OPTIONAL)
for t in missing:
    print(f"{t}  {used[t]}")
sys.exit(1 if missing else 0)
