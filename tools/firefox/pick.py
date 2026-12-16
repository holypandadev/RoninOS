"""Firefox's packages at one version from Mozilla's Packages indexes (tools/firefox/make-list.sh).

    pick.py <amd64 Packages> <all Packages> <repository URL> <index date> [version]

Prints "url sha256 version" for the release channel's `firefox` and each `firefox-l10n-*` at that
version (the newest `firefox` when none is given); exit 1 when the version is not there.
"""
import functools, subprocess, sys


def stanzas(path):
    for block in open(path, encoding="utf-8").read().split("\n\n"):
        fields = {}
        for line in block.splitlines():
            if line and not line[0].isspace() and ":" in line:
                k, v = line.split(":", 1)
                fields[k] = v.strip()
        if fields.get("Package"):
            yield fields


def cmp(a, b):
    if a == b:
        return 0
    return -1 if subprocess.run(["dpkg", "--compare-versions", a, "lt", b]).returncode == 0 else 1


amd64, everything, repo, dated = sys.argv[1], sys.argv[2], sys.argv[3].rstrip("/"), sys.argv[4]
want = sys.argv[5] if len(sys.argv) > 5 else ""
browsers = [s for s in stanzas(amd64) if s["Package"] == "firefox"]
if not want:
    want = max((s["Version"] for s in browsers), key=functools.cmp_to_key(cmp), default="")
picked = [s for s in browsers if s["Version"] == want]
picked += sorted((s for s in stanzas(everything)
                  if s["Package"].startswith("firefox-l10n-") and s["Version"] == want),
                 key=lambda s: s["Package"])
if not want or not picked or picked[0]["Package"] != "firefox":
    sys.exit(f"pick: no firefox {want or '(any version)'} in the index")
print(f"# Firefox {want} from {repo}, index of {dated} (signature and sha256 checked by tools/firefox/make-list.sh)")
for s in picked:
    print(f"{repo}/{s['Filename'].removeprefix('./')} {s['SHA256']} {want}")
