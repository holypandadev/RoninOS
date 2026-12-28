#!/bin/bash
# Publish a batch of .deb files as a signed flat apt repository.
#
#   APT_SIGNING_KEY=<armored secret key> tools/publish-apt.sh <debs-dir> <batch-tag>
#   APT_SIGNING_KEY=<armored secret key> tools/publish-apt.sh --resign <batch-tag>|latest
#
# The same in stages, each in a job of its own when GitHub publishes (.github/workflows/publish.yml), so
# that nothing that opens a package or reads what is in it ever runs where the key is:
#   tools/publish-apt.sh --prepare <debs-dir> <new dir>          the packages under their published names, and their index
#   tools/publish-apt.sh --catalogue <batch dir> <new dir>       RoninHub's app catalogue and icons, from inside the packages
#   APT_SIGNING_KEY=... tools/publish-apt.sh --sign <index dir> <catalogue dir> <new dir> <batch-tag>
#                                                                the signature: only checksums, no package is there
#   tools/publish-apt.sh --publish <batch dir> <catalogue dir> <signed dir> <batch-tag>
#                                                                checked against the key PCs trust, then uploaded
#   tools/publish-apt.sh --resign-fetch <batch-tag>|latest <new dir>
#                                                                the lists of the batch that is out and what signs them,
#                                                                checked with the key PCs trust; says the batch's name
#   APT_SIGNING_KEY=... tools/publish-apt.sh --resign-sign <that dir> <new dir> <batch-tag>
#                                                                the same lists signed today, if this key signed them before
#   tools/publish-apt.sh --resign-put <signed dir> <batch-tag>   checked against that key and what is out now, then put there
#   tools/publish-apt.sh --digest <dir> [<digest>]               one sha256 of all the files in a folder: how a job
#                                                                knows it got what another made (fails when it is not <digest>)
#
# apt trusts a batch for 30 days after it was signed (Valid-Until), so a stolen old batch can't be
# served forever; --resign signs a published batch again with today's date (its packages and
# indexes stay as they are). The resign-apt workflow does that every week. Cut anywhere, it leaves PCs a
# signature apt takes, and run again it finishes (replace_on_github below).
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
stage=all nargs=2
case ${1:-} in
  --prepare|--catalogue) stage=${1#--}; shift ;;
  --sign|--publish) stage=${1#--} nargs=4; shift ;;
  --resign-fetch) stage=resign-fetch nargs=3 ;;
  --resign-sign) stage=resign-sign nargs=3; shift ;;
  --resign-put) stage="resign-put"; shift ;;
  --digest) stage=digest nargs=$(($# == 2 ? 1 : 2)); shift ;;
esac
[ $# -eq "$nargs" ] || { echo "usage: $0 <debs-dir> <batch-tag> | --resign <batch-tag>|latest | a stage (see its first lines)" >&2; exit 64; }
if [ "$stage" = digest ]; then
  [ -d "$1" ] || die "no folder $1"
  odd=$(find "$1" -mindepth 1 ! -type f -print -quit); [ -z "$odd" ] || die "not a plain file: $odd"
  [ -n "$(ls -A "$1")" ] || die "nothing in $1"
  digest=$(cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1)
  [ $# -eq 1 ] || [ "$digest" = "$2" ] || die "$1 is not what the job before made (${2:-it said nothing}): it is $digest"
  echo "$digest"; exit 0
fi
# the programs this starts never get the key in their environment
export -n APT_SIGNING_KEY
VALID_SECONDS=$((30 * 86400))
target=${APT_PUBLISH:-github}
gh_repo=${APT_GITHUB_REPO:-holypandadev/RoninOS}
resign=""
if [ "$1" = --resign ] || [ "$stage" = resign-fetch ]; then
  resign=1 tag=$2
  if [ "$tag" = latest ]; then
    case $target in
      local:*) tag=$(readlink "${target#local:}/latest" || true) ;;
      github) tag=$(gh release view -R "$gh_repo" --json tagName -q .tagName) \
                || die "GitHub did not say which batch is the latest: nothing was signed" ;;
    esac
  fi
elif [ "$stage" = sign ]; then
  tag=$4
elif [ "$stage" = resign-sign ]; then
  tag=$3
elif [ "$stage" = resign-put ]; then
  tag=$2
else
  debs=$1 tag=$2
  compgen -G "$debs/*.deb" >/dev/null || die "no .deb files in $debs"
fi
new_dir() { mkdir -p "$1"; [ -z "$(ls -A "$1")" ] || die "$1 is not empty"; out=$(cd "$1" && pwd); }
case $stage in
  prepare|catalogue) new_dir "$2"; tag=batch-00000000-0 ;;   # (it gets its name when it is signed)
  sign) new_dir "$3" ;;
  resign-fetch) new_dir "$3" ;;
  resign-sign) new_dir "$2" ;;
  publish) tag=$4 ;;
esac
[[ $tag =~ ^batch-[0-9]{8}-[0-9]+$ ]] || die "batch tag must look like batch-YYYYMMDD-N (got '$tag')"
case $stage in
  all|sign|resign-sign) [ -n "${APT_SIGNING_KEY:-}" ] || die "APT_SIGNING_KEY is not set" ;;
  *) [ -z "${APT_SIGNING_KEY:-}" ] || die "--$stage does not use the signing key: run it where the key is not" ;;
esac

tmpbase=/dev/shm; [ -w $tmpbase ] || tmpbase=${TMPDIR:-/tmp}
# the packages are unpacked on disk (they outgrow a container's 64 MB /dev/shm); only the key stays in memory
work=$(mktemp -d "${TMPDIR:-/tmp}/roninos-publish.XXXXXX")
gnupg=$(mktemp -d "$tmpbase/roninos-gnupg.XXXXXX"); chmod 700 "$gnupg"
trap 'gpgconf --homedir "$gnupg" --kill all 2>/dev/null || true; rm -rf "$work" "$gnupg"' EXIT

repo="$work/$tag"; mkdir "$repo"
# the lists of a batch, the only files the signature names: what is signed is these and no other (apt would
# take a Packages.gz or a Sources that came along with them)
arch=$(dpkg --print-architecture)
index=(Packages Packages.xz) catalogue=("Components-$arch.xml" "Components-$arch.xml.gz" icons-64x64.tar icons-64x64.tar.gz)
only() { # <dir> <name...>: just these plain files are in it
  local d=$1 n; shift
  [ "$(ls -A "$d" 2>/dev/null | LC_ALL=C sort)" = "$(printf '%s\n' "$@" | LC_ALL=C sort)" ] || die "$d must have just these: $*"
  for n; do [ -f "$d/$n" ] && [ ! -L "$d/$n" ] || die "not a plain file: $d/$n"; done
}

import_key() { printf '%s\n' "$APT_SIGNING_KEY" | gpg --homedir "$gnupg" --batch --quiet --import 2>/dev/null || die "cannot import the signing key"; }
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
  import_key
  gpg --homedir "$gnupg" --batch --yes --clearsign -o "$repo/InRelease" "$repo/Release"
  gpg --homedir "$gnupg" --batch --yes -abs -o "$repo/Release.gpg" "$repo/Release"
  grep -rqs "PRIVATE KEY" "$repo" && die "refusing to publish: key material in the batch"
  return 0
}

# GitHub changes one file of a release at a time, and none takes a name another has. So the new files go up whole
# beside the old ones, as <name>.new, and then each takes its name in two short calls: the old one goes, the new one
# is renamed. Between those two calls that name is missing. apt reads InRelease and, when it is not there, Release
# with its Release.gpg: so those two change first, while InRelease is there, and InRelease last, once they are a pair
# again. (gh's --clobber on the names PCs read deletes all three at once before it has sent any.)
on_github() { gh release view "$tag" -R "$gh_repo" --json assets -q '.assets[] | "\(.name) \(.state) \(.apiUrl)"'; }
replace_on_github() { # <dir> <name...>: the files of <dir> take the place of the ones out, in this order
  local d=$1 n have old new up=(); shift
  mkdir -p "$work/up"
  for n; do cp "$d/$n" "$work/up/$n.new"; up+=("$work/up/$n.new"); done
  # (--clobber: what a run that was cut left under these names, which no PC reads)
  gh release upload "$tag" -R "$gh_repo" --clobber "${up[@]}" && have=$(on_github) \
    || die "the new signature did not get to GitHub: what PCs read was not touched. Run this again"
  for n; do
    new=$(awk -v n="$n.new" '$1 == n && $2 == "uploaded" {print $3}' <<<"$have") old=$(awk -v n="$n" '$1 == n {print $3}' <<<"$have")
    [ -n "$new" ] || die "GitHub does not have the new $n whole. Run this again"
    { [ -z "$old" ] || gh api --silent -X DELETE "repos/$gh_repo/releases/assets/${old##*/}"; } \
      && gh api --silent -X PATCH "repos/$gh_repo/releases/assets/${new##*/}" -f name="$n" \
      || die "stopped while the new $n took the old one's place: PCs still have a good signature. Run this again to finish"
  done
}

# The key PCs trust; where the signing key is, its own public half.
keyring=${APT_KEYRING:-$here/../packages/roninos-archive-keyring/roninos-archive-keyring.pgp}
says() { # <dir> <file>: what its signature signs, read as apt does: InRelease or, without one, Release with Release.gpg
  rm -f "$2"
  if [ -f "$1/InRelease" ]; then gpgv -q --keyring "$keyring" --output "$2" "$1/InRelease" 2>/dev/null
  else gpgv -q --keyring "$keyring" "$1/Release.gpg" "$1/Release" 2>/dev/null && cp "$1/Release" "$2"; fi
}
check_three() { # <dir>: its InRelease, Release and Release.gpg, checked as a PC checks them, are of the same lists and this batch
  says "$1" "$work/said" && gpgv -q --keyring "$keyring" "$1/Release.gpg" "$1/Release" 2>/dev/null \
    || die "$tag is not signed with the key RoninOS PCs trust"
  cmp -s "$work/said" "$1/Release" || die "the two signatures of $tag are not of the same lists"
  grep -qxF "Description: RoninOS packages, $tag" "$1/Release" || die "the signature is not $tag's"
}
sums() { sed -n '/^SHA256:/,/^[^ ]/s/^ \([0-9a-f]\{64\}\) *[0-9]* \(.*\)$/\1  \2/p' "$1"; }   # <Release>, for sha256sum -c
same_but_dates() { diff <(grep -vE '^(Date|Valid-Until):' "$1") <(grep -vE '^(Date|Valid-Until):' "$2") >&2; }
signed_at() { date -u -d "$(sed -n 's/^Date: //p' "$1")" +%s; }

# Signing a published batch again, in three steps: what is out is read, signed, and put back. Only the lists are fetched,
# never the packages; the Release made from them is the same but for its dates.
read_out() { # <dir>: the lists that are out, and the signature PCs read
  local d=$1 have f site signed=(InRelease)
  case $target in
    local:*)
      site=${target#local:}
      [ -d "$site/$tag" ] || die "no batch $tag in $site"
      for f in "${index[@]}" "${catalogue[@]}" InRelease; do cp "$site/$tag/$f" "$d/" 2>/dev/null || true; done
      ;;
    github)
      gh release download "$tag" -R "$gh_repo" -D "$d" -p 'Packages*' -p 'Components-*' -p 'icons-*' \
        || die "no batch $tag in $gh_repo"
      have=$(on_github) || die "GitHub did not say what is in $tag: nothing was signed"
      # a run cut while InRelease was changing left Release and Release.gpg, which PCs read meanwhile
      grep -q '^InRelease uploaded ' <<<"$have" || signed=(Release Release.gpg)
      for f in "${signed[@]}"; do
        ! grep -q "^$f uploaded " <<<"$have" || gh release download "$tag" -R "$gh_repo" -D "$d" -p "$f" \
          || die "$f of $tag could not be read: nothing was signed"
      done
      ;;
    *) die "unknown APT_PUBLISH target: $target" ;;
  esac
  [ -f "$d/Packages" ] || die "batch $tag has no package index"
  [ -f "$d/InRelease" ] || { [ -f "$d/Release" ] && [ -f "$d/Release.gpg" ]; } || die "batch $tag has no signature to check against"
  says "$d" "$work/Release.out" || die "the batch's old signature does not check out; not re-signing $tag"
  (cd "$d" && sums "$work/Release.out" | sha256sum --quiet --strict -c) >&2 || die "the indexes of $tag changed since it was signed; not re-signing it"
}
sign_again() { # <dir>: what read_out left there, signed today
  local f signed=(InRelease); [ -f "$1/InRelease" ] || signed=(Release Release.gpg)
  only "$1" "${index[@]}" "${catalogue[@]}" "${signed[@]}"
  for f in "${index[@]}" "${catalogue[@]}"; do cp "$1/$f" "$repo/"; done
  sign_batch
  # Only what was signed before is signed again: the old index must carry this key's good signature,
  # and the new one must say the same but for its dates (the same indexes, with the same checksums).
  gpg --homedir "$gnupg" --batch --yes --export > "$work/own.pgp"; keyring=$work/own.pgp
  says "$1" "$work/Release.old" || die "the batch's old signature does not check out with the signing key; not re-signing $tag"
  same_but_dates "$work/Release.old" "$repo/Release" || die "the indexes of $tag changed since it was signed; not re-signing it"
}
put_again() { # <dir>: the three files sign_again made take the place of the ones out
  local d=$1 now=$work/now have f newest=0 at whole="" good=() todo=()
  check_three "$d"
  case $target in
    local:*) cp "$d/Release" "$d/InRelease" "$d/Release.gpg" "${target#local:}/$tag/"; resigned "$d"; return ;;
  esac
  # Run again, maybe days later, what is out may have changed: this signature goes only on its own batch, while PCs
  # read that one, and never over a later signature. What PCs read is not touched before all of it is known.
  if [ "$stage" = resign-put ]; then
    have=$(gh release view -R "$gh_repo" --json tagName -q .tagName) || die "GitHub did not say which batch is the latest: what PCs read was not touched. Run this again"
    if [ "$have" != "$tag" ]; then
      [[ $have =~ ^batch-[0-9]{8}-[0-9]+$ ]] && [ "$(printf '%s\n' "$tag" "$have" | sort -t- -k2,2n -k3,3n | tail -n 1)" = "$have" ] \
        || die "$have is the latest now, not $tag: nothing was changed"
      echo "$have is out now, signed when it was published: nothing to do for $tag"; return
    fi
  fi
  have=$(on_github) || die "GitHub did not say what is in $tag: what PCs read was not touched. Run this again"
  mkdir -p "$now"
  for f in Release Release.gpg InRelease; do
    ! grep -q "^$f uploaded " <<<"$have" || gh release download "$tag" -R "$gh_repo" -D "$now" -p "$f" \
      || die "$f of $tag could not be read: what PCs read was not touched. Run this again"
  done
  [ ! -f "$now/InRelease" ] || { says "$now" "$work/now.in" || die "the InRelease that is out does not check out: nothing was changed"; good+=("$work/now.in"); }
  # (Release and Release.gpg may be of two signings, cut half way: no PC reads them while InRelease is there)
  ! gpgv -q --keyring "$keyring" "$now/Release.gpg" "$now/Release" 2>/dev/null || good+=("$now/Release")
  [ "${#good[@]}" -gt 0 ] || die "batch $tag has no signature to check against: nothing was changed"
  for f in "${good[@]}"; do
    same_but_dates "$f" "$d/Release" || die "what is out in $tag is not what this signs: nothing was changed"
    at=$(signed_at "$f"); [ "$at" -le "$newest" ] || newest=$at
  done
  [ "${#good[@]}" -lt 2 ] || ! cmp -s "${good[@]}" || whole=1
  if [ "$newest" -gt "$(signed_at "$d/Release")" ]; then
    [ -n "$whole" ] || die "a later signature of $tag was cut half way, and this one is older: nothing was changed. Run that one's failed jobs again, or the whole workflow anew"
    echo "$tag was signed again later: nothing to do"; return
  fi
  # what a cut run of this same signature did is done. An InRelease that is missing goes first: with it back, the other two can change
  [ -f "$now/InRelease" ] || { replace_on_github "$d" InRelease; cp "$d/InRelease" "$now/"; }
  for f in Release Release.gpg InRelease; do cmp -s "$d/$f" "$now/$f" || todo+=("$f"); done
  [ "${#todo[@]}" = 0 ] || replace_on_github "$d" "${todo[@]}"
  resigned "$d"
}
resigned() { echo "re-signed $tag on $target, valid until $(sed -n 's/^Valid-Until: //p' "$1/Release")"; }
case $stage in
  resign-fetch) read_out "$out"; echo "$tag"; exit 0 ;;
  resign-sign)
    sign_again "$1"
    cp "$repo/Release" "$repo/InRelease" "$repo/Release.gpg" "$out/"; echo "signed $tag again, valid until $(sed -n 's/^Valid-Until: //p' "$out/Release")"; exit 0 ;;
  resign-put) only "$1" Release InRelease Release.gpg; put_again "$1"; exit 0 ;;
esac
if [ -n "$resign" ]; then
  import_key; gpg --homedir "$gnupg" --batch --yes --export > "$work/own.pgp"; keyring=$work/own.pgp
  mkdir "$work/out"; read_out "$work/out"; sign_again "$work/out"; put_again "$repo"; exit 0
fi
if [ "$stage" = sign ]; then
  only "$1" "${index[@]}"; only "$2" "${catalogue[@]}"
  cp "$1"/* "$2"/* "$repo/"
  sign_batch
  cp "$repo/Release" "$repo/InRelease" "$repo/Release.gpg" "$out/"
  echo "signed $tag, valid until $(sed -n 's/^Valid-Until: //p' "$out/Release")"
  exit 0
fi
if [ "$stage" = catalogue ]; then rmdir "$repo"; repo=$(cd "$debs" && pwd); fi

if [ "$stage" = all ] || [ "$stage" = prepare ]; then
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
fi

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
case $stage in
  all) compose_catalogue "$repo" ;;
  catalogue) compose_catalogue "$out"; exit 0 ;;
esac
if [ "$stage" != publish ]; then
  (
    cd "$repo"
    apt-ftparchive packages . > Packages
    xz -k -9 Packages
  )
fi
case $stage in
  prepare) mv "$repo"/* "$out/"; exit 0 ;;
  all) sign_batch ;;
esac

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
    # (when it was asked already, before anything was touched, that is the one)
    github)  prev=${out_now-$(gh release view -R "$gh_repo" --json tagName -q .tagName 2>/dev/null)} \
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
# What goes up is checked as a PC checks it: the signature by the key PCs trust, this batch's lists by the
# signature, each package by its list. Nothing else goes with them but kernel.key, which no PC reads.
check_signed() {
  check_three "$repo"
  sums "$repo/Release" > "$work/sums"
  index_files "$repo/Packages" | awk '{print $2 "  " $1}' >> "$work/sums"
  (cd "$repo" && sha256sum --quiet --strict -c "$work/sums") >&2 || die "$tag is not what was signed"
  diff <(cut -c67- "$work/sums" | LC_ALL=C sort) \
    <(find "$repo" -mindepth 1 ! -name Release ! -name InRelease ! -name Release.gpg ! -name kernel.key -printf '%P\n' | LC_ALL=C sort) >&2 || die "$tag has files nothing signed names"
}
if [ "$stage" = publish ]; then
  only "$2" "${catalogue[@]}"; only "$3" Release InRelease Release.gpg
  cp -l "$debs"/* "$repo/" 2>/dev/null || cp "$debs"/* "$repo/"
  cp "$2"/* "$3"/* "$repo/"
  check_signed
  if [ "$target" = github ]; then
    # Run again after it failed, maybe days later: its name was signed, so it is the same batch again. One that
    # is out, or older than the one out, changes nothing; one that stopped half way is made again whole.
    # GitHub not answering is not "nothing is out": taken for that, this would delete the batch PCs read, or put
    # an older one over it. The list of a repository with no release is empty, and gh says it went well; when it
    # does not, this stops here, with nothing touched
    ask() { gh release list -R "$gh_repo" --limit 200 --json tagName,isLatest,isDraft -q '.[] | "\(.tagName) \(.isLatest) \(.isDraft)"' \
              || die "GitHub did not say what is out: what PCs read was not touched. Run this job again"; }
    there=$(ask)
    out_now=$(awk '$2 == "true" {print $1}' <<<"$there")
    # "latest" in other hands, or in none: the newest other batch that went up whole
    [[ $out_now =~ ^batch-[0-9]{8}-[0-9]+$ ]] \
      || out_now=$(awk -v t="$tag" '$1 ~ /^batch-[0-9]+-[0-9]+$/ && $1 != t && $3 == "false" {print $1}' <<<"$there" | sort -t- -k2,2n -k3,3n | tail -n 1)
    if [ -n "$out_now" ] && [ "$(printf '%s\n' "$tag" "$out_now" | sort -t- -k2,2n -k3,3n | tail -n 1)" = "$out_now" ]; then
      echo "$out_now is out already: nothing to publish for $tag"; exit 0
    fi
    there_is() { awk -v t="$1" '$1 == t {found = 1} END {exit !found}' <<<"$there"; }
    if there_is "$tag" && ! gh release delete "$tag" -R "$gh_repo" --yes --cleanup-tag; then
      # gh fails as well when the release went and there was no git tag to clean up, as with a draft
      there=$(ask)
      ! there_is "$tag" || die "what $tag left half way could not be deleted: what PCs read was not touched. Run this job again"
    fi
  fi
fi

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
