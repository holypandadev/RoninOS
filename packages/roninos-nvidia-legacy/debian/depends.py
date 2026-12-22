#!/usr/bin/env python3
"""Print a Depends list from a mirror list ("url sha256 version"): the branch's own packages (at
nvidia-driver's version) at exactly that version, the helpers it brings (EGL platform libraries,
dkms) at that version or newer."""
import sys

entries = []
for line in open(sys.argv[1]):
    if not line.strip() or line.startswith("#"):
        continue
    url, _sha, version = line.split()
    name, _v, arch = url.rsplit("/", 1)[1].removesuffix(".deb").split("_")
    entries.append((name, arch, version))
branch = next(v for n, a, v in entries if n == "nvidia-driver")
# its kernel modules, built already for the RoninOS kernel (packages/roninos-modules)
modules = [f"roninos-nvidia-legacy-modules (>= {branch})"]
print(", ".join([f"{n}{':i386' if a == 'i386' else ''} ({'=' if v == branch else '>='} {v})" for n, a, v in entries] + modules))
