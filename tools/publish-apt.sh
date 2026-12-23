#!/bin/bash
# Publish a batch of .deb files as a signed flat apt repository.
#
#   APT_SIGNING_KEY=<armored secret key> tools/publish-apt.sh <debs-dir> <batch-tag>
#   APT_SIGNING_KEY=<armored secret key> tools/publish-apt.sh --resign <batch-tag>|latest
#
# apt trusts a batch for 30 days after it was signed (Valid-Until), so a stolen old batch can't be
# served forever; --resign signs a published batch again with today's date (its packages and
# indexes stay as they are). The resign-apt workflow does that every week.
#
# APT_PUBLISH selects the target:
#   github (default)  new release <batch-tag> in $APT_GITHUB_REPO (default holypandadev/RoninOS),
#                     marked "latest" only after every file is uploaded; older batches than the
#                     previous one are deleted (never this one). Users follow .../releases/latest/download/,
#                     which leads to the newest batch alone: what a PC with an older list asks for
#                     is carried in it (carry_replaced below)
#   local:<dir>       <dir>/<batch-tag>/ plus an atomic <dir>/latest symlink (used by tests)
# SOURCE_COMMIT: the commit the packages were built and tested from; the batch says it, so the daily
# check can tell whether main reached people (tools/watch/unpublished.sh).
# The key only ever lives in a temporary GnuPG home in memory and is wiped on exit.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)

die() { echo "publish-apt: $*" >&2; exit 1; }
[ $# -eq 2 ] || { echo "usage: $0 <debs-dir> <batch-tag> | --resign <batch-tag>|latest" >&2; exit 64; }
VALID_SECONDS=$((30 * 86400))
target=${APT_PUBLISH:-github}
gh_repo=${APT_GITHUB_REPO:-holypandadev/RoninOS}
resign=""
if [ "$1" = --resign ]; then
  resign=1 tag=$2
  if [ "$tag" = latest ]; then
    case $target in
      local:*) tag=$(readlink "${target#local:}/latest" || true) ;;
      github) tag=$(gh release view -R "$gh_repo" --json tagName -q .tagName || true) ;;
    esac
  fi
else
  debs=$1 tag=$2
  compgen -G "$debs/*.deb" >/dev/null || die "no .deb files in $debs"
fi
[[ $tag =~ ^batch-[0-9]{8}-[0-9]+$ ]] || die "batch tag must look like batch-YYYYMMDD-N (got '$tag')"
[ -n "${APT_SIGNING_KEY:-}" ] || die "APT_SIGNING_KEY is not set"

tmpbase=/dev/shm; [ -w $tmpbase ] || tmpbase=${TMPDIR:-/tmp}
# the packages are unpacked on disk (they outgrow a container's 64 MB /dev/shm); only the key stays in memory
work=$(mktemp -d "${TMPDIR:-/tmp}/roninos-publish.XXXXXX")
gnupg=$(mktemp -d "$tmpbase/roninos-gnupg.XXXXXX"); chmod 700 "$gnupg"
trap 'gpgconf --homedir "$gnupg" --kill all 2>/dev/null || true; rm -rf "$work" "$gnupg"' EXIT

repo="$work/$tag"; mkdir "$repo"

# The Release file lists the indexes with their checksums and the dates apt checks; signed twice
# (InRelease, and Release + Release.gpg for older clients).
sign_batch() {
  (
    cd "$repo"
    rm -f Release InRelease Release.gpg
    apt-ftparchive \
      -o APT::FTPArchive::Release::Origin=RoninOS \
      -o APT::FTPArchive::Release::Label=RoninOS \
      -o APT::FTPArchive::Release::Suite=trixie \
      -o APT::FTPArchive::Release::Codename=trixie \
      -o APT::FTPArchive::Release::Description="RoninOS packages, $tag" \
      -o APT::FTPArchive::Release::ValidTime=$VALID_SECONDS \
      -o 'APT::FTPArchive::Release::Patterns::=Components-*.xml*' \
      release . > "$work/Release"
    mv "$work/Release" Release
  )
  printf '%s\n' "$APT_SIGNING_KEY" | gpg --homedir "$gnupg" --batch --quiet --import 2>/dev/null || die "cannot import the signing key"
  gpg --homedir "$gnupg" --batch --yes --clearsign -o "$repo/InRelease" "$repo/Release"
  gpg --homedir "$gnupg" --batch --yes -abs -o "$repo/Release.gpg" "$repo/Release"
  grep -rqs "PRIVATE KEY" "$repo" && die "refusing to publish: key material in the batch"
  return 0
}

if [ -n "$resign" ]; then
  # Only the indexes are fetched (never the packages); the Release made from them is the same
  # but for its dates, then it replaces the old one in place.
  case $target in
    local:*)
      site=${target#local:}
      [ -d "$site/$tag" ] || die "no batch $tag in $site"
      find "$site/$tag" -maxdepth 1 -type f ! -name '*.deb' ! -name 'Release' ! -name 'InRelease' ! -name 'Release.gpg' -exec cp -t "$repo" {} +
      cp "$site/$tag/InRelease" "$work/InRelease.old" 2>/dev/null || true
      ;;
    github)
      gh release download "$tag" -R "$gh_repo" -D "$repo" -p 'Packages*' -p 'Components-*' -p 'icons-*' \
        || die "no batch $tag in $gh_repo"
      gh release download "$tag" -R "$gh_repo" -D "$work/old" -p InRelease && mv "$work/old/InRelease" "$work/InRelease.old" || true
      ;;
    *) die "unknown APT_PUBLISH target: $target" ;;
  esac
  [ -f "$repo/Packages" ] || die "batch $tag has no package index"
  [ -f "$work/InRelease.old" ] || die "batch $tag has no InRelease to check against"
  sign_batch
  # Only what was signed before is signed again: the old index must carry this key's good signature,
  # and the new one must say the same but for its dates (the same indexes, with the same checksums).
  gpg --homedir "$gnupg" --batch --quiet --output "$work/Release.old" --decrypt "$work/InRelease.old" 2>/dev/null \
    || die "the batch's old signature does not check out with the signing key; not re-signing $tag"
  diff <(grep -vE '^(Date|Valid-Until):' "$work/Release.old") <(grep -vE '^(Date|Valid-Until):' "$repo/Release") >&2 \
    || die "the indexes of $tag changed since it was signed; not re-signing it"
  case $target in
    local:*) cp "$repo/Release" "$repo/InRelease" "$repo/Release.gpg" "$site/$tag/" ;;
    github) gh release upload "$tag" -R "$gh_repo" --clobber "$repo/Release" "$repo/Release.gpg" "$repo/InRelease" ;;
  esac
  echo "re-signed $tag on $target, valid until $(sed -n 's/^Valid-Until: //p' "$repo/Release")"
  exit 0
fi
# Each file under the name GitHub keeps for a release asset (it turns ~ and % into .); the index is
# written from these names, so apt asks for what GitHub serves. Versions inside stay as they are.
for deb in "$debs"/*.deb; do
  n=$(basename "$deb"); n=$(printf '%b' "${n//%/\\x}")   # mirrored files: %7e, %2b as in the URL
  n=${n//\~/.}
  [[ $n =~ ^[A-Za-z0-9._+-]+$ ]] || die "file name GitHub would change: $n"
  cp "$deb" "$repo/$n"
done
# the key the RoninOS kernel's packages were built under: CI and the ISO take them from here instead of
# building them again while it stays the same (tools/kernel/fetch.sh)
[ ! -f "$debs/kernel.key" ] || cp "$debs/kernel.key" "$repo/kernel.key"

# App catalogue for RoninHub: one AppStream XML catalogue (with each component's <pkgname>)
# and one tarball of 64x64 icons, built from the packages that ship metainfo.
compose_catalogue() {
  local out=$1 x c pkg data
  mkdir -p "$work/icons" "$work/parts"
  for deb in "$repo"/*.deb; do
    pkg=$(dpkg-deb -f "$deb" Package)
    x="$work/x/$pkg"; c="$work/c/$pkg"; mkdir -p "$x" "$c"
    dpkg-deb -x "$deb" "$x"
    compgen -G "$x/usr/share/metainfo/*.xml" >/dev/null || continue
    appstreamcli compose --no-color --origin=roninos --prefix=/usr \
      --result-root="$c" --data-dir="$c/data" --icons-dir="$c/icons" "$x" >/dev/null \
      || die "appstreamcli compose failed for $pkg"
    data=$(compgen -G "$c/data/*.xml*" | head -n1) || continue
    # one <pkgname> per component, right after its <id>
    zcat -f "$data" | sed -e '/^<?xml/d' -e '/<components[ >]/d' -e '/<\/components>/d' \
      -e "s|^\( *\)<id>\(.*\)</id>\$|\1<id>\2</id>\n\1<pkgname>$pkg</pkgname>|" > "$work/parts/$pkg.xml"
    [ -d "$c/icons/64x64" ] && cp "$c/icons/64x64"/*.png "$work/icons/" 2>/dev/null || true
  done
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<components version="1.0" origin="roninos">'
    cat "$work/parts"/*.xml 2>/dev/null || true
    echo '</components>'
  } > "$out/Components-$(dpkg --print-architecture).xml"
  tar -C "$work/icons" --sort=name --owner=0 --group=0 --numeric-owner -cf "$out/icons-64x64.tar" .
  # Both forms, like Packages and Packages.xz: apt only fetches a file whose uncompressed name the Release lists.
  gzip -9nk "$out/Components-$(dpkg --print-architecture).xml" "$out/icons-64x64.tar"
}
compose_catalogue "$repo"
(
  cd "$repo"
  apt-ftparchive packages . > Packages
  xz -k -9 Packages
)
sign_batch

# A PC whose package list was read before this batch asks .../latest/download/ for the files that
# list names, and "latest" is this batch alone (21 Dec: a 404 on the replaced roninos-nvidia during an
# install). So the batch also carries, outside its index, the files the batch before named or carried
# that it replaces, for CARRY_DAYS from when each was first replaced (re-uploading never restarts that).
# carried.txt: one "<file> <replaced at, epoch> <sha256>" line per carried file. Near GitHub's limit of
# 1000 files a release, the oldest replaced go first: carrying never fails the publish.
CARRY_DAYS=7
warn() { echo "publish-apt: warning: $*" >&2; [ -z "${GITHUB_ACTIONS:-}" ] || echo "::warning::publish-apt: $*"; }
index_files() { # <Packages>: "<file> <sha256>" per package
  awk '/^Filename: /{f=$2; sub(/^\.\//, "", f)} /^SHA256: /{h=$2} /^$/{if (f != "") print f, h; f=""} END{if (f != "") print f, h}' "$1"
}
carry_replaced() {
  local prev="" p="$work/prev" now max room name when sum kept=0 own
  local -x LC_ALL=C   # sort and join in one order
  now=${APT_PUBLISH_NOW:-$(date +%s)}; max=${APT_PUBLISH_MAX_FILES:-950}
  carry="$work/carry"; mkdir -p "$p" "$carry"; : > "$carry/carried.txt"
  case $target in
    local:*) prev=$(readlink "${target#local:}/latest" 2>/dev/null || true)
             [ -z "$prev" ] || { cp "${target#local:}/$prev/Packages" "$p/" 2>/dev/null || true; cp "${target#local:}/$prev/carried.txt" "$p/" 2>/dev/null || true; } ;;
    # the batch PCs read now: the one marked latest (not the newest by name: a publish that stopped
    # before marking its batch leaves a newer one no PC has read)
    github)  prev=$(gh release view -R "$gh_repo" --json tagName -q .tagName 2>/dev/null) \
               || { warn "could not tell which batch is the latest: this batch carries nothing"; return 0; }
             [[ $prev =~ ^batch-[0-9]{8}-[0-9]+$ ]] && [ "$prev" != "$tag" ] || prev=""
             # (the batches before this change have no carried.txt)
             [ -z "$prev" ] || { gh release download "$prev" -R "$gh_repo" -p Packages -D "$p" >/dev/null 2>&1 || true
                                 gh release download "$prev" -R "$gh_repo" -p carried.txt -D "$p" >/dev/null 2>&1 || true; } ;;
  esac
  [ -n "$prev" ] || return 0
  before=$prev
  [ -f "$p/Packages" ] || { warn "could not read $prev's index: this batch carries nothing from it"; return 0; }
  touch "$p/carried.txt"
  index_files "$repo/Packages" | sort > "$work/new.idx"
  index_files "$p/Packages" | sort > "$work/prev.idx"
  # same name, other content: a PC with the old list gets a file that fails its check, and no carrying helps
  awk '{print $1, $3}' "$p/carried.txt" | cat - "$work/prev.idx" | sort -u \
    | join "$work/new.idx" - | awk '$2 != $3 {print $1}' | sort -u | while read -r name; do
      warn "$name changed since $prev but kept its name: a PC with the older list fails to download it until it reads the list again"
    done
  # what the batch before named or carried, not named here, replaced under CARRY_DAYS ago; newest first
  { awk -v t="$now" '{print $1, t, $2}' "$work/prev.idx"; cat "$p/carried.txt"; } \
    | sort -k1,1 -k2,2n | awk '!seen[$1]++' \
    | join -v 1 - <(cut -d' ' -f1 "$work/new.idx") \
    | awk -v t="$now" -v keep=$((CARRY_DAYS * 86400)) 't - $2 < keep' | sort -k2,2nr > "$work/candidates"
  own=$(ls "$repo" | wc -l); room=$((max - own - 1))
  while read -r name when sum; do
    if [ "$kept" -ge "$room" ]; then warn "not carrying $name (replaced $(date -u -d "@$when" +%F)): the batch would pass $max files"; continue; fi
    case $target in
      local:*) cp "${target#local:}/$prev/$name" "$carry/" 2>/dev/null || true ;;
      github)  gh release download "$prev" -R "$gh_repo" -p "$name" -D "$carry" >/dev/null 2>&1 || true ;;
    esac
    if [ "$(sha256sum "$carry/$name" 2>/dev/null | cut -d' ' -f1)" != "$sum" ]; then
      rm -f "$carry/$name"; warn "not carrying $name: it could not be fetched from $prev as it was"; continue
    fi
    echo "$name $when $sum" >> "$carry/carried.txt"; kept=$((kept + 1))
  done < "$work/candidates"
  [ "$room" -ge 0 ] || { rm -f "$carry/carried.txt"; warn "the batch alone has $own files: not even its carried list fits under $max"; }
  [ "$kept" = 0 ] || echo "carrying $kept file(s) $prev replaced"
  [ -n "$(ls -A "$carry")" ] || carry=""
  return 0
}
carry="" before=""   # before: the batch people had until this one
carry_replaced

case $target in
  local:*)
    site=${target#local:}; mkdir -p "$site"
    rm -rf "${site:?}/$tag"; cp -a "$repo" "$site/$tag"
    [ -z "$carry" ] || cp -a "$carry"/. "$site/$tag/"
    ln -sfn "$tag" "$site/.latest.new" && mv -T "$site/.latest.new" "$site/latest"
    ;;
  github)
    # carried files go up with the batch's own, before it is marked latest
    gh release create "$tag" -R "$gh_repo" --title "Package batch $tag" \
      --notes "RoninOS package batch $tag. Used by apt; not a system image. Source code of the programs in it that are shipped as upstream binaries under a copyleft licence: https://github.com/$gh_repo/releases/tag/sources${SOURCE_COMMIT:+. Packages of commit $SOURCE_COMMIT}" --latest=false "$repo"/* ${carry:+"$carry"/*}
    gh release edit "$tag" -R "$gh_repo" --latest
    # the batch is out by now: older ones left behind are removed by the next publish
    "$here/prune-batches.sh" "$gh_repo" "$tag" "$before" || warn "could not remove the older batches; the next publish will"
    ;;
  *) die "unknown APT_PUBLISH target: $target" ;;
esac
echo "published $tag ($(ls "$repo"/*.deb | wc -l) packages) to $target"
