#!/usr/bin/env python3
"""Closure of Nvidia driver packages for one branch, from a verified Packages index.

   closure.py <Packages> <version> <root[:arch]>...  -> lines: name arch version sha256 filename

With PREFER=<another Packages index>, a helper (not at the branch's version) that this index also
carries at the same version is printed from there, with "prefer" as a sixth column: Nvidia builds
those libraries separately for Debian 12 and 13, under one file name.

Packages at the branch's version are followed through Depends and Pre-Depends. A dependency that
the index carries only at other versions (the EGL platform libraries libnvidia-egl-*, which Debian
13 ships too old) is taken at the newest version the index has, and followed in turn. Dependencies
the index does not carry come from Debian and are left out.

With KEEP=<the mirror list before this one>, a package it had at its driver's version is taken too
while the index has it at the new one, though nothing asks for it any more. The PCs that have it
would otherwise be left with the old one, which holds the old driver: the update would have to
remove it, and RoninHub refuses the whole batch then (620.70.10 stopped asking for libnvidia-fbc1)."""
import os
import re
import sys
from functools import cmp_to_key

import subprocess


def vercmp(a, b):  # dpkg's own order (no python3-apt in the build container)
    if a == b:
        return 0
    return -1 if subprocess.run(["dpkg", "--compare-versions", a, "lt", b]).returncode == 0 else 1


idx, ver, roots = sys.argv[1], sys.argv[2], sys.argv[3:]
by_name = {}
for para in open(idx).read().split("\n\n"):
    f = dict(re.findall(r"^([\w-]+): (.*)$", para, re.M))
    if "Package" in f:
        by_name.setdefault((f["Package"], f["Architecture"]), []).append(f)


provided = {}  # name -> a package of the branch that Provides it (nvidia-kernel-support provides
for (n, a), fs in by_name.items():  # nvidia-installer-cleanup, which it also Conflicts with)
    for f in fs:
        if f["Version"] == ver:
            for p in f.get("Provides", "").split(","):
                if p.strip():
                    provided.setdefault((p.strip().split(" ")[0], a), n)


def pick(name, arch):
    if not any(f["Version"] == ver for a in (arch, "all") for f in by_name.get((name, a), [])):
        for a in (arch, "all"):
            if (name, a) in provided:
                name = provided[(name, a)]
                break
    for a in (arch, "all"):
        cands = by_name.get((name, a))
        if not cands:
            continue
        same = [f for f in cands if f["Version"] == ver]
        if same:
            return same[0]
        return max(cands, key=cmp_to_key(lambda x, y: vercmp(x["Version"], y["Version"])))
    return None


# Debian's own: Nvidia's repositories for Debian 12 and 13 each carry a dkms_3.4.5-1_all.deb with
# different contents, which cannot share one flat repository; trixie's dkms (3.2) is new enough.
DEBIAN = {"dkms"}
seen, todo = {}, []
for r in roots:
    n, _, a = r.partition(":")
    todo.append((n, a or "amd64"))
if os.environ.get("KEEP"):
    old = []
    for line in open(os.environ["KEEP"]):
        m = re.search(r"/([^/_\s]+)_([^/_\s]+)_([a-z0-9]+)\.deb \S+ (\S+)", line)
        if m:
            old.append((m[1], m[3], m[4]))
    was = {v for n, a, v in old if n == "nvidia-driver"}
    for n, a, v in old:
        if v in was and any(f["Version"] == ver for f in by_name.get((n, a), [])):
            todo.append((n, a))
while todo:
    n, a = todo.pop()
    if n in DEBIAN:
        continue
    f = pick(n, a)
    if f is None or (f["Package"], f["Architecture"]) in seen:
        continue
    seen[(f["Package"], f["Architecture"])] = f
    for field in ("Pre-Depends", "Depends"):
        for alt in f.get(field, "").split(","):
            d = alt.split("|")[0].strip().split(" ")[0]
            if d:
                todo.append((d.partition(":")[0], a))
prefer = {}
if os.environ.get("PREFER"):
    for para in open(os.environ["PREFER"]).read().split("\n\n"):
        g = dict(re.findall(r"^([\w-]+): (.*)$", para, re.M))
        if "Package" in g:
            prefer[(g["Package"], g["Architecture"], g["Version"])] = g
for (n, a), f in sorted(seen.items()):
    g = prefer.get((n, a, f["Version"])) if f["Version"] != ver else None
    if g:
        print(n, a, g["Version"], g["SHA256"], g["Filename"], "prefer")
    else:
        print(n, a, f["Version"], f["SHA256"], f["Filename"])
