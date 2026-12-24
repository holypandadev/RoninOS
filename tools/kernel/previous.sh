#!/bin/bash
# The kernel before this tree's: the one people have now. packages/roninos-modules builds the drivers for it
# too, so a new driver has nothing to compile for it on the PCs that keep it to go back to. Only its headers
# are needed, pinned in versions.toml ([files.roninos-modules], fetched/linux-headers-previous.deb) from the
# published repository, whose signed index gives their sha256.
#   tools/kernel/previous.sh         pins the published kernel's headers. Run it when kernel/ moves to a new
#                                    kernel (the daily check does: tools/watch/kernel.py)
#   tools/kernel/previous.sh check   exit 1 when this tree has a new kernel and does not pin the published one
# While this tree's kernel is the published one, or nothing is published, what is pinned stays.
# The address is the newest batch's: it has the file while that kernel is the newest and for a week after
# (tools/publish-apt.sh); by then the publish has put a copy in "upstream" (tools/publish-upstream.sh).
set -euo pipefail
die() { echo "kernel-previous: $*" >&2; exit 1; }
cd "$(dirname "$0")/../.."
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
rc=0; tools/kernel/index.sh "$w" || rc=$?
[ "$rc" != 3 ] || exit 0
[ "$rc" = 0 ] || exit 1
field() { awk -v p="$1" -v f="$2:" '$0 == "Package: " p {s=1} s && $1 == f {sub(/^[^ ]* /, ""); print; exit} /^$/ {s=0}' "$w/Packages"; }
headers() { grep -oE 'linux-headers-[0-9][^ ,]*-roninos' | head -n 1; }
have=$(headers < packages/linux-roninos/debian/control)
new=$(field linux-headers-roninos Depends | headers) || die "the repository has no RoninOS kernel"
if [ "$new" = "$have" ]; then echo "kernel-previous: ${have#linux-headers-} is the published kernel: what is pinned stays"; exit 0; fi
f=$(field "$new" Filename); f=${f#./}; sum=$(field "$new" SHA256)
[[ $f =~ ^linux-headers-[A-Za-z0-9.+_-]+\.deb$ ]] && [[ $sum =~ ^[0-9a-f]{64}$ ]] || die "the repository has no $new"
line="  { url = \"https://github.com/holypandadev/RoninOS/releases/latest/download/$f\", sha256 = \"$sum\", dest = \"fetched/linux-headers-previous.deb\" },"
if [ "${1:-}" = check ]; then
  grep -qxF -- "$line" versions.toml || die "this kernel is new and people have ${new#linux-headers-}: run tools/kernel/previous.sh, so the drivers are built for that one too"
  exit 0
fi
awk -v line="$line" '
  /^\[/ && !/^\]/ { mine = ($0 == "[files.roninos-modules]") }
  mine && /dest = "fetched\/linux-headers-previous\.deb"/ { next }
  mine && $0 == "]" { print line; done = 1; mine = 0 }
  { print }
  END { exit !done }' versions.toml > "$w/versions.toml" || die "versions.toml has no [files.roninos-modules]"
cat "$w/versions.toml" > versions.toml
echo "kernel-previous: the drivers are built for ${new#linux-headers-} too"
