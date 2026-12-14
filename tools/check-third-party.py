#!/usr/bin/python3 -I
"""Checks what docs/third-party-binaries.md promises about the pins in versions.toml.

    tools/check-third-party.py [versions.toml] [docs/third-party-binaries.md]

Every pinned file comes over https with its sha256, and every [files.*], [mirror.*] and [pkg.*]
entry is named on the page (as `kind.name`), so a new one can't be added without saying why.
Prints each problem; exit 1 when there is one.
"""
import re, sys, tomllib

versions = sys.argv[1] if len(sys.argv) > 1 else "versions.toml"
page = open(sys.argv[2] if len(sys.argv) > 2 else "docs/third-party-binaries.md").read()
pins = tomllib.load(open(versions, "rb"))
bad = []
for kind in ("files", "mirror", "pkg", "deb"):
    for name, e in pins.get(kind, {}).items():
        url = e.get("url") or e.get("dsc")
        files = [{"url": url, "sha256": e.get("sha256", "")}] if url else e.get("fetch", [])
        for f in files:
            if not f.get("url", "").startswith("https://"):
                bad.append(f"{kind}.{name}: not over https: {f.get('url')}")
            if not re.fullmatch(r"[0-9a-f]{64}", f.get("sha256", "")):
                bad.append(f"{kind}.{name}: no sha256 for {f.get('url')}")
        if kind != "deb" and f"`{kind}.{name}`" not in page:
            bad.append(f"{kind}.{name}: not on {sys.argv[2] if len(sys.argv) > 2 else 'docs/third-party-binaries.md'}")
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
