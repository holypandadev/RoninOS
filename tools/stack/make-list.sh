#!/bin/bash
# The backports gate: every package RoninOS takes from Debian's trixie-backports (kernel and its
# headers, firmware, Mesa and the graphics stack in 64 and 32 bit, Wayland, libinput, ...), at the
# newest version backports has, as apt itself would install them on a RoninOS system.
#
#   tools/stack/make-list.sh <dir with RoninOS .debs>     (in the build container: tools/build/run.sh)
#
# Writes mirror/backports.list ("url sha256 version" per line, served by the RoninOS repository
# through [mirrorset.backports]) and the gate block of roninos-branding's apt preferences: those
# packages come from the RoninOS repository only, so a new backports version reaches people after
# .github/workflows/watch.yml built and tested RoninOS with it. Packages apt fetches are checked
# against Debian's signed indexes by apt itself; the sha256 written is the one those indexes give.
set -euo pipefail
debs=${1:?directory of RoninOS .debs}
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
pref=$root/packages/roninos-branding/files/preferences.d/roninos
list=$root/mirror/backports.list

# A clean apt view: trixie and trixie-backports, 64 and 32 bit, RoninOS's own packages, and
# the backports selection (tools/stack/backports.pref, so backports' newest versions are candidates).
dpkg --add-architecture i386
sed -i 's/^Components: main$/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources
printf 'Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie-backports\nComponents: main contrib non-free non-free-firmware\nSigned-By: /usr/share/keyrings/debian-archive-keyring.pgp\n' \
  > /etc/apt/sources.list.d/backports.sources
r=$(mktemp -d); chmod 755 "$r"; cp "$debs"/*.deb "$r"/
(cd "$r" && dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null)
echo "deb [trusted=yes] file:$r ./" > /etc/apt/sources.list.d/roninos-local.list
cp "$root/tools/stack/backports.pref" /etc/apt/preferences.d/roninos
apt-get update -qq

# What RoninOS installs: the desktop, the kernel headers DKMS needs, and the 32-bit stack Steam
# and Wine pull in. And the development files of the graphics stack and of Hyprland's libraries
# (building Wayland apps, Hyprland plugins): the gate pins them to these versions, and backports
# keeps only its newest one, so the RoninOS repository serves them too or they could not install.
want=(roninos-desktop linux-headers-roninos
      wine32:i386 libgl1-mesa-dri:i386 libglx-mesa0:i386 libegl-mesa0:i386 mesa-vulkan-drivers:i386
      mesa-va-drivers:i386 libwayland-client0:i386 libgbm1:i386
      libwayland-dev libwayland-bin libxkbcommon-dev libxkbregistry-dev libegl1-mesa-dev libgbm-dev
      libgl1-mesa-dev libgles2-mesa-dev mesa-common-dev libxkbcommon-x11-dev libwayland-egl-backend-dev
      libhyprutils-dev libhyprlang-dev libhyprcursor-dev libhyprgraphics-dev libaquamarine-dev
      libhyprwire-dev hyprwire-scanner libcpptrace-dev libudis86-dev libhyprtoolkit-dev)
sim=$(apt-get -s install --no-install-recommends "${want[@]}")
# "Inst name (version Debian Backports:stable-backports [arch])"
mapfile -t picked < <(sed -nE 's/^Inst ([^ ]+) (\[[^]]*\] )?\(([^ ]+) [^)]*Debian Backports[^)]*\[([a-z0-9]+)\]\)$/\1 \3 \4/p' <<<"$sim")
[ ${#picked[@]} -gt 0 ] || { echo "no backports packages found" >&2; exit 1; }

{
  echo "# trixie-backports packages RoninOS installs, served by the RoninOS repository (tools/stack/make-list.sh)"
  for p in "${picked[@]}"; do
    read -r name version arch <<<"$p"
    n=${name%%:*}
    # 'url' file size SHA256:hash, from apt's verified indexes
    line=$(apt-get download --print-uris -qq "$n:$arch=$version" | head -n1)
    url=$(cut -d"'" -f2 <<<"$line"); sha=$(awk '{print $4}' <<<"$line"); sha=${sha#SHA256:}
    [[ $url == http*://* && ${#sha} -eq 64 ]] || { echo "no download for $n:$arch=$version" >&2; exit 1; }
    echo "$url $sha $version"
  done | sort -u
} > "$list"

# The gate block: every binary package built from the same Debian sources as the list (so a
# -dev or a new library of Mesa, Wayland, the kernel ... cannot slip in either) is pinned to the
# version the check tested, from wherever it comes (the RoninOS repository, a local folder, or
# Debian while it still has it: building RoninOS takes them from there); and to anything the RoninOS
# repository serves, which is only what the daily check tested. Without that second pin a new version
# came only in a second update, once the first had installed the new version pins (audit 2026-12-15,
# N3). Any other backports version of them is never installed.
# apt takes a version's priority from the first record that matches it, so the gate goes first.
gate=$(mktemp)
py=$(mktemp)
cat > "$py" <<'PY'
import re, sys
from collections import defaultdict
from urllib.parse import unquote
listed = {}  # name -> version, from the list
for line in open(sys.argv[1]):
    if line.startswith("#") or not line.strip():
        continue
    url, sha, ver = line.split()[:3]
    listed[unquote(url.rsplit("/", 1)[1]).split("_", 1)[0]] = ver
src_of, bins = {}, defaultdict(set)  # backports index: binary -> source, source -> binaries
if True:  # backports' package indexes on stdin (apt keeps them compressed)
    for para in sys.stdin.read().split("\n\n"):
        d = dict(re.findall(r"^([\w-]+): (.*)$", para, re.M))
        if "Package" not in d:
            continue
        src = d.get("Source", d["Package"]).split()[0]
        src_of[d["Package"]] = src
        bins[src].add(d["Package"])
by_ver = defaultdict(set)
for name, ver in listed.items():
    for b in bins[src_of[name]]:
        by_ver[ver].add(b)
print("# BEGIN gate (written by tools/stack/make-list.sh from mirror/backports.list)")
print("# The tested versions of what RoninOS takes from trixie-backports, and nothing newer:")
print("# a new version reaches people once the daily check (.github/workflows/watch.yml)")
print("# built and tested RoninOS with it and the RoninOS repository serves it.")
# A bare name pins only the native (64-bit) package: the 32-bit ones (Steam, Wine) are named too.
both = lambda names: " ".join(sorted(names) + [n + ":i386" for n in sorted(names)])
for ver in sorted(by_ver):
    print(f"Package: {both(by_ver[ver])}\nPin: version {ver}\nPin-Priority: 990\n")
allnames = set().union(*by_ver.values())
print(f"Package: {both(allnames)}\nPin: release o=RoninOS\nPin-Priority: 990\n")
print(f"Package: {both(allnames)}\nPin: release o=Debian Backports\nPin-Priority: -1")
print("# END gate")
PY
for f in /var/lib/apt/lists/*_trixie-backports_*_Packages*; do /usr/lib/apt/apt-helper cat-file "$f"; echo; done \
  | python3 -I "$py" "$list" > "$gate"
python3 -I - "$pref" "$gate" <<'EOF'
import re, sys
pref, gate = sys.argv[1], open(sys.argv[2]).read()
s = open(pref).read()
s = re.sub(r"# BEGIN gate.*?# END gate\n\n?", "", s, flags=re.S)
head, sep, rest = s.partition("\n\n")  # after the file's opening comment
open(pref, "w").write(head + sep + gate + "\n" + rest)
EOF
echo "$(grep -vc '^#' "$list") packages in $list"
