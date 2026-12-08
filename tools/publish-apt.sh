#!/bin/bash
# Publish a batch of .deb files as a signed flat apt repository.
#
#   APT_SIGNING_KEY=<armored secret key> tools/publish-apt.sh <debs-dir> <batch-tag>
#
# APT_PUBLISH selects the target:
#   github (default)  new release <batch-tag> in $APT_GITHUB_REPO (default holypandadev/RoninOS),
#                     marked "latest" only after every file is uploaded; older batches than the
#                     previous one are deleted. Users follow .../releases/latest/download/
#   local:<dir>       <dir>/<batch-tag>/ plus an atomic <dir>/latest symlink (used by tests)
# The key only ever lives in a temporary GnuPG home in memory and is wiped on exit.
set -euo pipefail

die() { echo "publish-apt: $*" >&2; exit 1; }
[ $# -eq 2 ] || { echo "usage: $0 <debs-dir> <batch-tag>" >&2; exit 64; }
debs=$1 tag=$2
[[ $tag =~ ^batch-[0-9]{8}-[0-9]+$ ]] || die "batch tag must look like batch-YYYYMMDD-N"
[ -n "${APT_SIGNING_KEY:-}" ] || die "APT_SIGNING_KEY is not set"
compgen -G "$debs/*.deb" >/dev/null || die "no .deb files in $debs"
target=${APT_PUBLISH:-github}

tmpbase=/dev/shm; [ -w $tmpbase ] || tmpbase=${TMPDIR:-/tmp}
work=$(mktemp -d "$tmpbase/roninos-publish.XXXXXX")
gnupg=$(mktemp -d "$tmpbase/roninos-gnupg.XXXXXX"); chmod 700 "$gnupg"
trap 'gpgconf --homedir "$gnupg" --kill all 2>/dev/null || true; rm -rf "$work" "$gnupg"' EXIT

repo="$work/$tag"; mkdir "$repo"
cp "$debs"/*.deb "$repo"/
(
  cd "$repo"
  apt-ftparchive packages . > Packages
  xz -k -9 Packages
  apt-ftparchive \
    -o APT::FTPArchive::Release::Origin=RoninOS \
    -o APT::FTPArchive::Release::Label=RoninOS \
    -o APT::FTPArchive::Release::Suite=trixie \
    -o APT::FTPArchive::Release::Codename=trixie \
    -o APT::FTPArchive::Release::Description="RoninOS packages, $tag" \
    release . > Release
)
printf '%s\n' "$APT_SIGNING_KEY" | gpg --homedir "$gnupg" --batch --quiet --import 2>/dev/null || die "cannot import the signing key"
gpg --homedir "$gnupg" --batch --yes --clearsign -o "$repo/InRelease" "$repo/Release"
gpg --homedir "$gnupg" --batch --yes -abs -o "$repo/Release.gpg" "$repo/Release"
grep -rqs "PRIVATE KEY" "$repo" && die "refusing to publish: key material in the batch"

case $target in
  local:*)
    site=${target#local:}; mkdir -p "$site"
    rm -rf "${site:?}/$tag"; cp -a "$repo" "$site/$tag"
    ln -sfn "$tag" "$site/.latest.new" && mv -T "$site/.latest.new" "$site/latest"
    ;;
  github)
    gh_repo=${APT_GITHUB_REPO:-holypandadev/RoninOS}
    gh release create "$tag" -R "$gh_repo" --title "Package batch $tag" \
      --notes "RoninOS package batch $tag. Used by apt; not a system image." --latest=false "$repo"/*
    gh release edit "$tag" -R "$gh_repo" --latest
    # keep this batch and the previous one
    gh release list -R "$gh_repo" --limit 200 --json tagName -q '.[].tagName' \
      | grep -E '^batch-[0-9]{8}-[0-9]+$' | sort -t- -k2,2n -k3,3n | head -n -2 \
      | while read -r old; do gh release delete "$old" -R "$gh_repo" --yes --cleanup-tag; done
    ;;
  *) die "unknown APT_PUBLISH target: $target" ;;
esac
echo "published $tag ($(ls "$repo"/*.deb | wc -l) packages) to $target"
