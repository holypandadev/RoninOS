#!/usr/bin/env python3
"""Print a Depends list from a mirror list ("url sha256 version"): the branch's own packages (at
nvidia-driver's version) at exactly that version, the helpers it brings (EGL platform libraries,
dkms) at that version or newer, and a package RoninOS patches at RoninOS's build of that version."""
import sys

entries = []
patched = []
for line in open(sys.argv[1]):
    if line.startswith("# patched by RoninOS (packages/"):
        name, rest = line.split("(packages/", 1)[1].split("): ", 1)
        patched.append(f"{name} (>= {rest.split()[2]}+roninos1)")
        continue
    if not line.strip() or line.startswith("#"):
        continue
    url, _sha, version = line.split()
    name, _v, arch = url.rsplit("/", 1)[1].removesuffix(".deb").split("_")
    entries.append((name, arch, version))
branch = next(v for n, a, v in entries if n == "nvidia-driver")
# its kernel modules, built already for the RoninOS kernel (packages/roninos-modules)
modules = [f"roninos-nvidia-modules (>= {branch})"]
print(", ".join([f"{n}{':i386' if a == 'i386' else ''} ({'=' if v == branch else '>='} {v})" for n, a, v in entries] + modules + patched))
