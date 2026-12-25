#!/bin/bash
# Keep a copy of every upstream file versions.toml pins ([pkg.*] and [files.*] downloads, and
# [mirror.*] files and [mirrorset.*] lists outside Debian's pool: Firefox, the Nvidia drivers) in the
# GitHub release "upstream", each under its sha256.
# tools/fetch-pinned takes a file from there when its own site does not answer, and checks it
# against that sha256; Debian's pool already has snapshot.debian.org behind it. Files already there
# stay, so an older pinned version can still be built.
#
#   tools/publish-upstream.sh
#
# A file that cannot be downloaded now is reported and left for the next publish: a site that is
# down must not fail the publish of a batch that is already out.
# UPSTREAM_PUBLISH: github (default, the release "upstream" in $APT_GITHUB_REPO) or local:<dir> (tests).
# UPSTREAM_FETCH: the download command, <url> <file> (default tools/fetch-pinned).
# UPSTREAM_MISSED: where the URLs not copied this time are listed (default out/upstream-missed.txt),
# which the publish puts in an issue.
set -euo pipefail

die() { echo "publish-upstream: $*" >&2; exit 1; }
root=$(cd "$(dirname "$0")/.." && pwd)
target=${UPSTREAM_PUBLISH:-github}
fetch=${UPSTREAM_FETCH:-$root/tools/fetch-pinned}
gh_repo=${APT_GITHUB_REPO:-holypandadev/RoninOS}

# <sha256><TAB><url> for each pinned upstream file
list=$(python3 - "${VERSIONS_FILE:-$root/versions.toml}" "$root" <<'PY'
import re, sys, tomllib
data = tomllib.load(open(sys.argv[1], "rb"))
pool = re.compile(r"^https?://(deb|ftp)\.debian\.org/debian/pool/")
seen = set()
def out(url, sha):
    sha = sha.lower()
    if not re.fullmatch(r"[0-9a-f]{64}", sha):
        sys.exit(f"bad sha256 for {url}")
    if sha not in seen and not pool.match(url):
        seen.add(sha); print(sha, url, sep="\t")
for e in data.get("pkg", {}).values():
    out(e["url"], e["sha256"])
for e in data.get("files", {}).values():
    for f in e.get("fetch", []):
        out(f["url"], f["sha256"])
for e in data.get("mirror", {}).values():
    out(e["url"], e["sha256"])
root = sys.argv[2]
for e in data.get("mirrorset", {}).values():
    path = e["list"] if e["list"].startswith("/") else f"{root}/{e['list']}"
    for line in open(path):
        if line.strip() and not line.startswith("#"):
            url, sha = line.split()[:2]
            out(url, sha)
# the RoninOS kernel's sources (kernel/kernel.toml)
k = tomllib.load(open(f"{root}/kernel/kernel.toml", "rb"))
for part in ("linux", "cachyos", "base"):
    out(k[part]["url"], k[part]["sha256"])
PY
) || die "cannot read versions.toml"
[ -n "$list" ] || die "no upstream file listed in versions.toml"

work=$(mktemp -d "${TMPDIR:-/tmp}/roninos-upstream.XXXXXX")
trap 'rm -rf "$work"' EXIT

case $target in
  local:*) site=${target#local:}; mkdir -p "$site"; have=$(ls "$site") ;;
  github)
    if ! gh release view upstream -R "$gh_repo" >/dev/null 2>&1; then
      # a pre-release that is never "latest": every PC reads its updates from .../releases/latest/
      gh release create upstream -R "$gh_repo" --prerelease --latest=false --title "Upstream files" --notes \
"Copies of the upstream files RoninOS builds from, each named by its sha256, so a build still works
when an upstream site is down. The build checks every copy against the sha256 pinned in versions.toml.
Not used by apt." \
        || die "cannot create the release \"upstream\""
    fi
    have=$(gh release view upstream -R "$gh_repo" --json assets -q '.assets[].name') ;;
  *) die "unknown UPSTREAM_PUBLISH target: $target" ;;
esac

# GitHub takes at most 1000 assets per release, and each Firefox or Nvidia release adds ~100. Room
# is made before uploading: the copies to add plus those kept stay within UPSTREAM_MAX, dropping the
# oldest copies nothing pins any more (a build of an old commit then needs the upstream site for those).
max=${UPSTREAM_MAX:-900}
pinned=$(cut -f1 <<<"$list")
case $target in
  local:*) all=$(cd "$site" && ls -tr) ;;
  github)
    rid=$(gh api "repos/$gh_repo/releases/tags/upstream" -q .id) || die "cannot read the release \"upstream\""
    # oldest first, across every page
    all=$(gh api --paginate "repos/$gh_repo/releases/$rid/assets?per_page=100" -q '.[] | "\(.created_at) \(.name)"' \
          | sort | cut -d' ' -f2) || die "cannot list the copies" ;;
esac
have=$all
adding=$(grep -cvxF -f <(printf '%s\n' "$have") <<<"$pinned" || true)
[ "$(grep -c . <<<"$pinned")" -le "$max" ] || die "more pinned files than UPSTREAM_MAX ($max): raise it or split the release"
extra=$(( $(grep -c . <<<"$all" || true) + adding - max ))
while [ "$extra" -gt 0 ] && IFS= read -r name; do
  [ -n "$name" ] || continue
  grep -qxF "$name" <<<"$pinned" && continue
  case $target in
    local:*) rm -f "$site/$name" ;;
    github) gh release delete-asset upstream "$name" -R "$gh_repo" -y >/dev/null || continue ;;
  esac
  echo "dropped the copy $name: nothing pins it any more"
  have=$(grep -vxF "$name" <<<"$have" || true)
  extra=$((extra - 1))
done <<<"$all"

missed=0
missed_list=${UPSTREAM_MISSED:-$root/out/upstream-missed.txt}
mkdir -p "$(dirname "$missed_list")"; : > "$missed_list"
while IFS=$'\t' read -r sum url; do
  grep -qxF "$sum" <<<"$have" && continue
  if ! "$fetch" "$url" "$work/$sum"; then
    echo "publish-upstream: $url not copied this time: its site did not answer" >&2
    echo "$url" >> "$missed_list"; missed=$((missed + 1)); continue
  fi
  # a fake fetch in the tests writes the URL; a real one must give the pinned file
  if [ "$fetch" = "$root/tools/fetch-pinned" ]; then
    echo "$sum  $work/$sum" | sha256sum -c --quiet - >/dev/null 2>&1 || die "checksum mismatch for $url"
  fi
  case $target in
    local:*) cp "$work/$sum" "$site/$sum" ;;
    github) gh release upload upstream -R "$gh_repo" "$work/$sum" || die "cannot upload $url" ;;
  esac
  rm -f "$work/$sum"
  echo "copied $url"
done <<<"$list"
[ "$missed" -eq 0 ] || echo "publish-upstream: $missed file(s) not copied this time" >&2
