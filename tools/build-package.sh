#!/bin/bash
# Build one package directory (packages/<name>, or any directory holding debian/) into .deb files.
#
#   tools/build-package.sh <package-dir> [--out DIR]     (default DIR: out/debs)
#
# Upstream sources come from versions.toml (or $VERSIONS_FILE):
#   [pkg.<name>]  version, url, sha256   -> tarball, checksum-verified, unpacked, debian/ overlaid
#   [git.<name>]  repo, commit           -> git checkout of that exact commit and its submodules, debian/ overlaid
#   [files.<name>] version, fetch = [{url, sha256, dest}, ...]
#                                        -> the directory is the source; each file is checksum-verified
#                                           and put at <dest> in it (a dest ending in / unpacks a tarball,
#                                           dropping its single top directory if it has one)
#   [deb.<name>]  dsc, sha256            -> a Debian source package (normally from sid), the .dsc
#                                           checksum-verified (it pins its own files), rebuilt for
#                                           trixie as <version>~roninos13+<rev> against trixie-backports;
#                                           rev (default 1) is raised when its patches change: patches
#                                           records their sha256 (the files in name order, one stream)
#                                           the directory needs no debian/ (it holds a README)
# [pkg.*], [git.*] and [deb.*] sources get the directory's patches/*.patch (-p1) before the build.
#   no entry                             -> the directory itself is the whole source (native package)
# A directory with debian/build-from-backports takes its build dependencies from trixie-backports,
# as [deb.*] packages do (roninos-snap builds against our Hyprland, whose libraries come from there).
# Packages already in the output directory are offered as build dependencies and preferred, so a
# package can build against another one built before it.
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
[ -d "$dir" ] || die "no directory $dir"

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
logs=$(dirname "$out")/build-logs; rm -f "$logs/$name.log"
# Always the same folder (this runs only in the build container, one build at a time): a package
# that keeps the folder it was built in (quickshell, in its compiler flags) is then the same file
# in every build, CI's and the ISO's alike (16 Dec: CI's and the ISO's quickshell differed).
work=/tmp/roninos-build; rm -rf "$work"; mkdir "$work"; trap 'rm -rf "$work"' EXIT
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
elif name in data.get("deb", {}):
    e = data["deb"][name]; print("deb", e["dsc"], e["sha256"], f'{e.get("rev", 1)}|{e.get("patches", "")}|{e.get("suite", "sid")}', sep="\t")
elif name in data.get("files", {}):
    print("files", "-", "-", "-", sep="\t")
    for f in data["files"][name]["fetch"]:
        print(f["url"], f["sha256"], f["dest"], sep="\t")
else:
    print("native", "-", "-", "-", sep="\t")
EOF
)
IFS=$'\t' read -r kind a b c <<<"$(head -n1 <<<"$entry")"
[ "$kind" = deb ] || [ -d "$dir/debian" ] || die "$dir has no debian/ directory"

case $kind in
  pkg)
    "$root/tools/fetch-pinned" "$b" "$work/orig" "$c" || die "cannot download $b"
    echo "$c  $work/orig" | sha256sum -c --quiet - >/dev/null 2>&1 || die "checksum mismatch for $name ($b)"
    mkdir "$work/unpack" "$src"
    # a .zip (some upstreams ship only that) or any tarball
    if [ "$(head -c2 "$work/orig")" = PK ]; then python3 -m zipfile -e "$work/orig" "$work/unpack"
    else tar -xf "$work/orig" -C "$work/unpack"; fi
    shopt -s dotglob
    top=("$work/unpack"/*)
    if [ ${#top[@]} -eq 1 ] && [ -d "${top[0]}" ]; then mv "${top[0]}"/* "$src"/; else mv "$work/unpack"/* "$src"/; fi
    shopt -u dotglob
    cp -a "$dir/." "$src/"
    ;;
  git)
    git clone -q "$a" "$src" && git -C "$src" checkout -q "$b" || die "cannot check out $a at $b"
    # Submodules at the commits the pinned commit records (file: allowed for local test repositories).
    git -C "$src" -c protocol.file.allow=always submodule --quiet update --init --recursive \
      || die "cannot check out the submodules of $a at $b"
    find "$src" -name .git -prune -exec rm -rf {} +
    cp -a "$dir/." "$src/"
    ;;
  native)
    cp -a "$dir" "$src"
    ;;
  deb)
    mkdir "$work/dsc"; dsc="$work/dsc/$(basename "$a")"
    "$root/tools/fetch-pinned" "$a" "$dsc" || die "cannot download $a"
    echo "$b  $dsc" | sha256sum -c --quiet - >/dev/null 2>&1 || die "checksum mismatch for $name ($a)"
    # The .dsc lists its files with their sha256; dpkg-source checks them while unpacking.
    awk '/^Checksums-Sha256:/{f=1; next} /^[^ ]/{f=0} f && NF==3 {print $3}' "$dsc" | while read -r f; do
      [[ $f != */* ]] || die "bad file name '$f' in $a"
      "$root/tools/fetch-pinned" "${a%/*}/$f" "$work/dsc/$f" || die "cannot download ${a%/*}/$f"
    done
    # No --no-check: that would skip the sums. The .dsc's own signature is not needed, its sha256 is pinned.
    dpkg-source --require-strong-checksums -x "$dsc" "$src" >/dev/null 2>"$work/dpkg-source.err" \
      || { cat "$work/dpkg-source.err" >&2; die "cannot unpack $a"; }
    # The rebuild is <version>~roninos13+<rev>. Its patches are recorded by their sum: a change to
    # them stops the build until rev is raised, or an installed PC would see no new version and keep
    # the old build (audit 20 Dec: Hyprland's new patch stayed ~roninos13+1).
    # From sid (the default) it sorts below that same version, so Debian's own takes over once it
    # reaches trixie. With suite = "trixie" Debian already has that version there, without our patch:
    # <version>+roninos13+<rev> sorts above it, and above its security updates (+deb13u1), which the
    # daily check brings with the patch on. The same for "trixie-backports".
    IFS='|' read -r rev want suite <<<"$c"
    case $suite in
      sid) mark="~" ;;
      trixie|trixie-backports) mark="+"; [ -n "$want" ] || die "$name comes from $suite without a patch: Debian's own package does" ;;
      *) die "bad suite '$suite' for $name in versions.toml (sid, trixie or trixie-backports)" ;;
    esac
    [[ $rev =~ ^[1-9][0-9]*$ ]] || die "bad rev '$rev' for $name in versions.toml"
    have=
    if compgen -G "$dir/patches/*.patch" >/dev/null; then
      have=$(LC_ALL=C; cat "$dir"/patches/*.patch | sha256sum | cut -d' ' -f1)
    fi
    [ "$have" = "$want" ] || die "the patches of $name changed: raise rev (now $rev) in its [deb.$name] entry in versions.toml and set patches = \"$have\""
    v=$(dpkg-parsechangelog -l "$src/debian/changelog" -S Version)
    (cd "$src" && DEBFULLNAME=holypanda.dev DEBEMAIL=239265931+holypandadev@users.noreply.github.com \
      dch -b -v "${v}${mark}roninos13+${rev}" -D trixie --force-distribution "Rebuilt for RoninOS on Debian 13 trixie." >/dev/null 2>&1) \
      || die "cannot add the RoninOS changelog entry to $name"
    # The entry takes the date of Debian's own, not the time of this build: the date sets
    # SOURCE_DATE_EPOCH, so the same pinned source gives the same .deb in every job (audit 9, 16 Dec:
    # the tested packages and the published ones, built in two jobs, differed in 20 rebuilds).
    debdate=$(dpkg-parsechangelog -l "$src/debian/changelog" -o 1 -c 1 -S Date)
    [ -n "$debdate" ] || die "no date in Debian's changelog entry for $name"
    sed -i "0,/^ -- /s|^\( -- .*>  \).*\$|\1$debdate|" "$src/debian/changelog"
    [ "$(dpkg-parsechangelog -l "$src/debian/changelog" -S Date)" = "$debdate" ] \
      || die "cannot date the RoninOS changelog entry of $name"
    ;;
  files)
    cp -a "$dir" "$src"
    n=0
    while IFS=$'\t' read -r url sum dest; do
      n=$((n + 1)); f="$work/fetch.$n"
      [[ $dest != /* && $dest != *..* ]] || die "bad dest '$dest' for $name"
      "$root/tools/fetch-pinned" "$url" "$f" "$sum" || die "cannot download $url"
      echo "$sum  $f" | sha256sum -c --quiet - >/dev/null 2>&1 || die "checksum mismatch for $name ($url)"
      if [[ $dest == */ ]]; then
        # unpack; a tarball holding one top directory has it stripped, like [pkg.*]
        mkdir -p "$src/$dest" "$work/u.$n"; tar -xf "$f" -C "$work/u.$n"
        shopt -s dotglob; top=("$work/u.$n"/*)
        if [ ${#top[@]} -eq 1 ] && [ -d "${top[0]}" ]; then mv "${top[0]}"/* "$src/$dest"; else mv "$work/u.$n"/* "$src/$dest"; fi
        shopt -u dotglob
      else
        mkdir -p "$(dirname "$src/$dest")"; mv "$f" "$src/$dest"
      fi
    done < <(tail -n +2 <<<"$entry")
    ;;
esac

# RoninOS patches to an upstream source (packages/<name>/patches/*.patch, -p1), in name order.
if [ "$kind" = pkg ] || [ "$kind" = git ] || [ "$kind" = deb ]; then
  for pt in "$dir"/patches/*.patch; do
    [ -e "$pt" ] || continue
    patch -d "$src" -p1 --quiet --forward < "$pt" || die "patch $(basename "$pt") does not apply to $name"
  done
fi

# debian/uses-debs: packages built here before this one whose files it reads without installing them
# (roninos-modules: the -dkms packages' sources). Copied into its source, so the cache key has them.
if [ -f "$src/debian/uses-debs" ]; then
  mkdir -p "$src/fetched"
  while read -r p; do
    [ -n "$p" ] || continue
    f=("$out/${p}"_*.deb)
    [ ${#f[@]} -eq 1 ] && [ -f "${f[0]}" ] || die "$name reads $p, built before it: one such package expected in $out"
    cp "${f[0]}" "$src/fetched/$p.deb"
  done < "$src/debian/uses-debs"
fi

cd "$src"
if compgen -G "$out/*.deb" >/dev/null; then
  # Packages built before this one, as a local apt source preferred over Debian's.
  mkdir "$work/repo"; ln -s "$out"/*.deb "$work/repo/"
  chmod 755 "$work" "$work/repo"   # apt reads it as the _apt user
  (cd "$work/repo" && dpkg-scanpackages -m . 2>/dev/null > Packages)
  echo "deb [trusted=yes] file:$work/repo ./" > /etc/apt/sources.list.d/roninos-built.list
  printf 'Package: *\nPin: origin ""\nPin-Priority: 995\n' > /etc/apt/preferences.d/roninos-built
  trap 'rm -rf "$work" /etc/apt/sources.list.d/roninos-built.list /etc/apt/preferences.d/roninos-built' EXIT
fi
# broken backports versions are never installed to build (tools/build/refused-backports)
cp "$root/tools/build/refused-backports" /etc/apt/preferences.d/roninos-refused
apt-get update -qq || die "apt-get update failed"
target=; opts=
if [ "$kind" = deb ]; then
  # As Debian's backports are built: backports first; Debian already ran the test suites in sid.
  target="-t trixie-backports"; opts="nocheck noautodbgsym parallel=$(nproc)"
elif [ -f debian/build-from-backports ]; then
  target="-t trixie-backports"
fi
mk-build-deps -i -r -t "apt-get -y -qq --no-install-recommends $target" debian/control >/dev/null

# Build cache ($RONINOS_DEB_CACHE, a directory; CI and the ISO keep it between runs): the packages a
# build made, under a key of everything the build reads. The source as built (patches applied),
# every package installed in the container with its version (the build dependencies just installed
# included), the exact file of each package built here that is installed (its version alone can stay
# while its contents change), this script, the refused versions, the container's Dockerfile and base
# image, and the build options. The same key means the same build; with reproducible builds that is
# the same file, and a cached file is used only if it still has the checksum it was stored with.
cache=; key=
if [ -n "${RONINOS_DEB_CACHE:-}" ]; then
  cache=$RONINOS_DEB_CACHE; [[ $cache == /* ]] || cache="$root/$cache"
  # each part checked on its own: a part that failed would give a key of what is left
  k="$work/cache-key"
  { echo "build-package 2"; echo "kind=$kind target=$target opts=$opts"; } > "$k"
  sha256sum "$root/tools/build-package.sh" "$root/tools/build/refused-backports" "$root/tools/build/Dockerfile" \
    "$root/tools/base-image" >> "$k" || die "cannot read the build tools for the cache key"
  dpkg-query -W -f '${Package} ${Version} ${Architecture}\n' > "$work/installed" || die "cannot list the installed packages"
  LC_ALL=C sort "$work/installed" >> "$k"
  while read -r p v ar; do
    f="$out/${p}_${v#*:}_${ar}.deb"
    if [ -f "$f" ]; then s=$(sha256sum < "$f") || die "cannot read $f"; echo "built here: $p $s" >> "$k"; fi
  done < "$work/installed"
  tar -C "$src" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cf "$work/src.tar" . || die "cannot read the source of $name"
  sha256sum < "$work/src.tar" >> "$k"; rm -f "$work/src.tar"
  key=$(sha256sum < "$k" | cut -c1-64)
  [ ${#key} -eq 64 ] || die "cannot make the build cache key for $name"
fi
if [ -n "$key" ] && [ -s "$cache/$key/SHA256SUMS" ] && (cd "$cache/$key" && sha256sum --quiet -c SHA256SUMS) >/dev/null 2>&1; then
  echo "build-package: $name from the cache (${key:0:12})" >&2
  awk '{print $2}' "$cache/$key/SHA256SUMS" | while read -r f; do cp "$cache/$key/$f" "$work/" || die "cannot copy $f from the cache"; done
  touch "$cache/$key/used"
else
  # RONINOS_REPRO_CHECK=1 (CI on pull requests): built twice, in the same folder, and every file must
  # be the same both times. CI and the ISO build apart and only the same files are published
  # (tools/same-debs.sh); a package that differs between builds used to pass while both took it from
  # the build cache, until one built it afresh (audit 18 Dec).
  # The value names the packages to check (tools/changed-packages.sh: those a pull request changes),
  # or is "all" (or 1).
  repro=""
  case " ${RONINOS_REPRO_CHECK:-} " in
    "  ") ;;
    *" all "* | " 1 " | *" $name "*) repro=1 ;;
  esac
  [ -n "$repro" ] && { cp -a "$src" "$work/.again" || die "cannot copy the source of $name"; }
  build() {
    DEB_BUILD_OPTIONS="$opts" dpkg-buildpackage -us -uc -b >"$work/build.log" 2>&1 || {
      # the whole log beside the output directory (the workflows keep it), and here the errors, each failed test
      # of Qt's with its values and place, and the end
      mkdir -p "$logs" && cp "$work/build.log" "$logs/$name.log" || true
      grep -m 8 -B 3 -A 6 ' error: ' "$work/build.log" >&2 || true
      grep -m 20 -A 4 '^FAIL!' "$work/build.log" >&2 || true
      tail -n 25 "$work/build.log" >&2; die "dpkg-buildpackage failed for $name"
    }
  }
  build
  if [ -n "$repro" ]; then
    mkdir "$work/.first"; mv "$work"/*.deb "$work/.first/"
    cd "$work"; rm -rf "$src"; mv "$work/.again" "$src"; cd "$src"
    build
    same=1
    for f in "$work/.first"/*.deb; do
      n=${f##*/}
      if ! cmp -s "$f" "$work/$n"; then
        echo "build-package: $n is not the same file when built twice (it is not reproducible: CI's and the ISO's builds would differ, and it could not be published)" >&2
        # diffoscope exits 1 when the files differ: that must not end the script before it says so
        if command -v diffoscope >/dev/null; then diffoscope --text - "$f" "$work/$n" 2>/dev/null | head -n 40 >&2 || true; fi
        same=
      fi
    done
    [ -n "$same" ] || die "$name differs between two builds"
    echo "build-package: $name built twice: the same files" >&2
  fi
  if [ -n "$key" ]; then
    # written beside, then renamed: an entry is whole or absent
    rm -rf "$cache/$key"; mkdir -p "$cache"; tmp=$(mktemp -d "$cache/.new.XXXXXX")
    cp "$work"/*.deb "$tmp/"; (cd "$tmp" && sha256sum -- *.deb > SHA256SUMS); touch "$tmp/used"
    chmod 755 "$tmp"; mv -T "$tmp" "$cache/$key"
    [ -n "${HOST_UID:-}" ] && chown -R "$HOST_UID:${HOST_GID:-$HOST_UID}" "$cache"
  fi
fi
cp "$work"/*.deb "$out"/
[ -n "${HOST_UID:-}" ] && chown "$HOST_UID:${HOST_GID:-$HOST_UID}" "$out" "$out"/*.deb
ls "$work"/*.deb | xargs -n1 basename
