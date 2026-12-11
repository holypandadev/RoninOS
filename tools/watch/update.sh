#!/bin/bash
# The daily check's first half (.github/workflows/watch.yml): look for a newer kernel, Mesa,
# firmware, Wayland ... in trixie-backports and a newer Nvidia driver in each branch, and write
# what changed into the tree (mirror lists, the apt gate, package versions and changelogs).
# The workflow then builds and tests RoninOS with it and publishes it only if every test passes.
#
#   tools/build/run.sh tools/watch/update.sh <dir with RoninOS .debs>
#
# Prints a short Markdown summary of what changed (nothing when nothing did) to out/watch.md.
set -euo pipefail
debs=${1:?directory of RoninOS .debs}
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
mkdir -p out; : > out/watch.md
nv() { echo "https://developer.download.nvidia.com/compute/cuda/repos/debian$1/x86_64"; }

# The newest version of a package in one of Nvidia's indexes, optionally only a branch (580.*).
newest() { # <debian 12|13> <package> [version prefix]
  curl -fsSL "$(nv "$1")/Packages.gz" | gzip -dc | python3 -I -c '
import re, subprocess, sys
name, prefix = sys.argv[1], sys.argv[2]
vs = [m for m in re.findall(r"^Package: (\S+)\n(?:.+\n)*?Version: (\S+)", sys.stdin.read(), re.M) if m[0] == name]
vs = [v for n, v in vs if v.startswith(prefix)]
best = vs[0]
for v in vs[1:]:
    if subprocess.run(["dpkg", "--compare-versions", v, "gt", best]).returncode == 0:
        best = v
print(best)' "$2" "${3:-}"
}

# A new top entry in a package's debian/changelog.
bump() { # <package dir> <new version> <text>
  local f=$1/debian/changelog name; name=$(head -n1 "$f" | cut -d' ' -f1)
  { printf '%s (%s) trixie; urgency=medium\n\n  * %s\n\n -- holypanda.dev <239265931+holypandadev@users.noreply.github.com>  %s\n\n' \
      "$name" "$2" "$3" "$(date -R)"; cat "$f"; } > "$f.new" && mv "$f.new" "$f"
}

# Nvidia: each branch follows its newest driver.
for b in "roninos-nvidia 13 nvidia-kernel-open-dkms" "roninos-nvidia-legacy 12 nvidia-kernel-dkms 580."; do
  read -r pkg deb kmod prefix <<<"$b"
  have=$(awk '/\/nvidia-driver_/{print $3; exit}' "packages/$pkg/mirror.list")
  want=$(newest "$deb" nvidia-driver "${prefix:-}")
  if [ "$want" != "$have" ]; then
    tools/nvidia/make-list.sh "$deb" "$want" "$kmod" > "packages/$pkg/mirror.list"
    bump "packages/$pkg" "${want%-*}" "Nvidia ${want%-*} driver (was ${have%-*}), built and tested by the daily check."
    echo "- Nvidia ($pkg): ${have%-*} → ${want%-*}" >> out/watch.md
  fi
done

# trixie-backports: the newest of everything RoninOS takes from it.
old=$(mktemp); cp mirror/backports.list "$old"
tools/stack/make-list.sh "$debs" >/dev/null
if ! cmp -s "$old" mirror/backports.list; then
  diff <(grep -v '^#' "$old" | awk '{n=$1; sub(/.*\//,"",n); sub(/_.*/,"",n); print n, $3}' | sort -u) \
       <(grep -v '^#' mirror/backports.list | awk '{n=$1; sub(/.*\//,"",n); sub(/_.*/,"",n); print n, $3}' | sort -u) \
    | sed -nE 's/^> (.+) (.+)$/- \1 → \2/p' >> out/watch.md || true
  v=$(dpkg-parsechangelog -l packages/roninos-branding/debian/changelog -S Version)
  bump packages/roninos-branding "${v%.*}.$(( ${v##*.} + 1 ))" \
    "Newer kernel, graphics and firmware from trixie-backports, built and tested by the daily check."
fi
cat out/watch.md
