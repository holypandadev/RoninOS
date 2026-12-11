#!/bin/bash
# The newest version of a package in Nvidia's Debian index (optionally one branch, e.g. 580.)
# that Flathub also serves GL extensions for, 64 and 32 bit: Flatpak apps (Steam, OBS) on an
# Nvidia card use org.freedesktop.Platform.GL.nvidia-<version>, and a driver Flathub has not
# caught up with would leave them without the card. Fails when no version qualifies.
#
#   tools/watch/nvidia-newest.sh <debian 12|13> <package> [version prefix]
set -euo pipefail
deb=${1:?debian release}; pkg=${2:?package}; prefix=${3:-}
command -v flatpak >/dev/null || { apt-get update -qq && apt-get install -y -qq flatpak >/dev/null; }
flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo >/dev/null 2>&1 || true
ext=$(mktemp); trap 'rm -f "$ext"' EXIT
flatpak remote-ls --user flathub --runtime --columns=application > "$ext"
curl -fsSL "https://developer.download.nvidia.com/compute/cuda/repos/debian$deb/x86_64/Packages.gz" | gzip -dc \
  | python3 -I -c '
import re, subprocess, sys
name, prefix, ext = sys.argv[1], sys.argv[2], set(open(sys.argv[3]).read().split())
def on_flathub(v):
    d = v.split("-")[0].replace(".", "-")
    return all(f"org.freedesktop.Platform.{g}.nvidia-{d}" in ext for g in ("GL", "GL32"))
vs = [v for n, v in re.findall(r"^Package: (\S+)\n(?:.+\n)*?Version: (\S+)", sys.stdin.read(), re.M)
      if n == name and v.startswith(prefix) and on_flathub(v)]
if not vs:
    sys.exit(1)
best = vs[0]
for v in vs[1:]:
    if subprocess.run(["dpkg", "--compare-versions", v, "gt", best]).returncode == 0:
        best = v
print(best)' "$pkg" "$prefix" "$ext"
