#!/bin/bash
# Build one package directory (packages/<name>, or any directory holding debian/) into .deb files.
#
#   tools/build-package.sh <package-dir> [--out DIR]     (default DIR: out/debs)
#
# Upstream sources come from versions.toml (or $VERSIONS_FILE):
#   [pkg.<name>]  version, url, sha256   -> tarball, checksum-verified, unpacked, debian/ overlaid
#   [git.<name>]  repo, commit           -> git checkout of that exact commit, debian/ overlaid
#   [files.<name>] version, fetch = [{url, sha256, dest}, ...]
#                                        -> the directory is the source; each file is checksum-verified
#                                           and put at <dest> in it (a dest ending in / unpacks a tarball)
#   no entry                             -> the directory itself is the whole source (native package)
# Outside the build container the script re-runs itself inside it.
set -euo pipefail

die() { echo "build-package: $*" >&2; exit 1; }
usage() { echo "usage: $0 <package-dir> [--out DIR]" >&2; exit 64; }

[ $# -ge 1 ] || usage
dir=${1%/}; shift
out=out/debs
while [ $# -gt 0 ]; do
  case $1 in
    --out) [ $# -ge 2 ] || usage; out=$2; shift 2 ;;
    *) usage ;;
  esac
done
[ -d "$dir/debian" ] || die "$dir has no debian/ directory"

if [ ! -e /.roninos-build ]; then
  root=$(git rev-parse --show-toplevel)
  mkdir -p "$out"
  rel() { local r; r=$(realpath --relative-to="$root" "$1"); [[ $r != ..* ]] || die "$1 must be inside the repository"; echo "$r"; }
  exec "$root/tools/build/run.sh" tools/build-package.sh "$(rel "$dir")" --out "$(rel "$out")"
fi

root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
versions=${VERSIONS_FILE:-$root/versions.toml}
name=$(basename "$dir")
mkdir -p "$out"; out=$(realpath "$out"); dir=$(realpath "$dir")
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
src="$work/$name"

# kind<TAB>a<TAB>b<TAB>c  from versions.toml
entry=$(python3 - "$versions" "$name" <<'EOF'
import sys, tomllib, os
path, name = sys.argv[1], sys.argv[2]
data = tomllib.load(open(path, "rb")) if os.path.exists(path) else {}
if name in data.get("pkg", {}):
    e = data["pkg"][name]; print("pkg", e["version"], e["url"], e["sha256"], sep="\t")
elif name in data.get("git", {}):
    e = data["git"][name]; print("git", e["repo"], e["commit"], "-", sep="\t")
elif name in data.get("files", {}):
    print("files", "-", "-", "-", sep="\t")
    for f in data["files"][name]["fetch"]:
        print(f["url"], f["sha256"], f["dest"], sep="\t")
else:
    print("native", "-", "-", "-", sep="\t")
EOF
)
IFS=$'\t' read -r kind a b c <<<"$(head -n1 <<<"$entry")"

case $kind in
  pkg)
    curl -fsSL "$b" -o "$work/orig" || die "cannot download $b"
    echo "$c  $work/orig" | sha256sum -c --quiet - >/dev/null 2>&1 || die "checksum mismatch for $name ($b)"
    mkdir "$work/unpack" "$src"
    tar -xf "$work/orig" -C "$work/unpack"
    shopt -s dotglob
    top=("$work/unpack"/*)
    if [ ${#top[@]} -eq 1 ] && [ -d "${top[0]}" ]; then mv "${top[0]}"/* "$src"/; else mv "$work/unpack"/* "$src"/; fi
    shopt -u dotglob
    cp -a "$dir/." "$src/"
    ;;
  git)
    git clone -q "$a" "$src" && git -C "$src" checkout -q "$b" || die "cannot check out $a at $b"
    rm -rf "$src/.git"
    cp -a "$dir/." "$src/"
    ;;
  native)
    cp -a "$dir" "$src"
    ;;
  files)
    cp -a "$dir" "$src"
    n=0
    while IFS=$'\t' read -r url sum dest; do
      n=$((n + 1)); f="$work/fetch.$n"
      [[ $dest != /* && $dest != *..* ]] || die "bad dest '$dest' for $name"
      curl -fsSL "$url" -o "$f" || die "cannot download $url"
      echo "$sum  $f" | sha256sum -c --quiet - >/dev/null 2>&1 || die "checksum mismatch for $name ($url)"
      if [[ $dest == */ ]]; then
        mkdir -p "$src/$dest"; tar -xf "$f" -C "$src/$dest"
      else
        mkdir -p "$(dirname "$src/$dest")"; mv "$f" "$src/$dest"
      fi
    done < <(tail -n +2 <<<"$entry")
    ;;
esac

cd "$src"
apt-get update -qq
mk-build-deps -i -r -t "apt-get -y -qq --no-install-recommends" debian/control >/dev/null
dpkg-buildpackage -us -uc -b >"$work/build.log" 2>&1 || { tail -n 40 "$work/build.log" >&2; die "dpkg-buildpackage failed for $name"; }
cp "$work"/*.deb "$out"/
[ -n "${HOST_UID:-}" ] && chown "$HOST_UID:${HOST_GID:-$HOST_UID}" "$out" "$out"/*.deb
ls "$work"/*.deb | xargs -n1 basename
