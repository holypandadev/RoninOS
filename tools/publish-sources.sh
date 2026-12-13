#!/bin/bash
# Publish the source code of the programs RoninOS ships as upstream binaries under a copyleft
# licence (GPL, LGPL, AGPL): every `source` URL of versions.toml, for the version pinned there,
# goes into the GitHub release "sources", next to the package batches. Files already there stay;
# old versions are kept, so the source of anything a PC may still run stays available.
#
#   tools/publish-sources.sh
#
# In a source URL, {v} is the entry's version and {v3} its first three parts (Helium's Chromium
# patches are tagged 0.23.1 for helium-bin 0.23.1.1).
# SOURCES_PUBLISH: github (default, the release "sources" in $APT_GITHUB_REPO) or local:<dir> (tests).
# SOURCES_FETCH: the download command, <url> <file> (default tools/fetch-pinned).
set -euo pipefail

die() { echo "publish-sources: $*" >&2; exit 1; }
root=$(cd "$(dirname "$0")/.." && pwd)
target=${SOURCES_PUBLISH:-github}
fetch=${SOURCES_FETCH:-$root/tools/fetch-pinned}
gh_repo=${APT_GITHUB_REPO:-holypandadev/RoninOS}

# <file name><TAB><url> for each source of each pinned version
list=$(python3 - "${VERSIONS_FILE:-$root/versions.toml}" <<'PY'
import re, sys, tomllib
data = tomllib.load(open(sys.argv[1], "rb"))
for kind, entries in data.items():
    for name, e in entries.items():
        for tmpl in e.get("source", []) if isinstance(e, dict) else []:
            v = e["version"]
            url = tmpl.replace("{v3}", ".".join(v.split(".")[:3])).replace("{v}", v)
            m = re.match(r"https://github\.com/[^/]+/([^/]+)/archive/refs/tags/(.+)$", url)
            # a GitHub tag archive is named the way GitHub names its download: <repo>-<tag>
            file = f"{m.group(1)}-{m.group(2)}" if m else url.rsplit("/", 1)[1]
            if not re.fullmatch(r"[A-Za-z0-9._+-]+", file):
                sys.exit(f"file name GitHub would change: {file}")
            print(file, url, sep="\t")
PY
) || die "cannot read versions.toml"
[ -n "$list" ] || die "no source listed in versions.toml"

work=$(mktemp -d "${TMPDIR:-/tmp}/roninos-sources.XXXXXX")
trap 'rm -rf "$work"' EXIT

case $target in
  local:*) site=${target#local:}; mkdir -p "$site"; have=$(ls "$site") ;;
  github)
    if ! gh release view sources -R "$gh_repo" >/dev/null 2>&1; then
      # a pre-release that is never "latest": every PC reads its updates from .../releases/latest/
      gh release create sources -R "$gh_repo" --prerelease --latest=false --title "Source code" --notes \
"Source code of the programs RoninOS ships as upstream binaries under a copyleft licence (fnm, matugen,
Zed, Helium, PeaZip), for every version RoninOS has shipped. Not used by apt.

Helium is built on Chromium: Helium's own code is here; the Chromium release it builds on is named in
helium-linux's downloads.ini and is published by the Chromium project at
https://commondatastorage.googleapis.com/chromium-browser-official/chromium-<version>.tar.xz" \
        || die "cannot create the release \"sources\""
    fi
    have=$(gh release view sources -R "$gh_repo" --json assets -q '.assets[].name') ;;
  *) die "unknown SOURCES_PUBLISH target: $target" ;;
esac

while IFS=$'\t' read -r file url; do
  grep -qxF "$file" <<<"$have" && continue
  "$fetch" "$url" "$work/$file" || die "cannot download $url"
  case $target in
    local:*) cp "$work/$file" "$site/$file" ;;
    github) gh release upload sources -R "$gh_repo" "$work/$file" || die "cannot upload $file" ;;
  esac
  rm -f "$work/$file"
  echo "published $file"
done <<<"$list"
