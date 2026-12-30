#!/bin/bash
# Publish the source code of the programs RoninOS ships as upstream binaries under a copyleft
# licence (GPL, LGPL, AGPL, MPL): every `source` URL of versions.toml, for the version pinned there,
# goes into the GitHub release "sources", next to the package batches. Files already there stay;
# old versions are kept, so the source of anything a PC may still run stays available.
#
#   tools/publish-sources.sh
#   tools/publish-sources.sh --list     what it would publish, <entry> <kind> <file> <url> <sha256>
#                                       tab-separated; reads nothing from the network
#
# In a source URL, {v} is the entry's version, {v3} its first three parts and {v1} its first.
# Every download must be the file pinned for it, or nothing more is published:
#   - a source URL: its sha256 in the entry's source_sha256 = { "<URL of the pinned version>" = "<sha256>" }
#     (tools/watch/upstream.py writes the new one when it moves the version);
#   - source = "dsc" in a [deb.*] entry (a sid rebuild): its whole Debian source package, the .dsc
#     checked against the entry's sha256 and each file it lists against the .dsc's own sums.
# SOURCES_PUBLISH: github (default, the release "sources" in $APT_GITHUB_REPO) or local:<dir> (tests).
# SOURCES_FETCH: the download command, <url> <file> [<sha256>] (default tools/fetch-pinned).
set -euo pipefail

die() { echo "publish-sources: $*" >&2; exit 1; }
root=$(cd "$(dirname "$0")/.." && pwd)
target=${SOURCES_PUBLISH:-github}
fetch=${SOURCES_FETCH:-$root/tools/fetch-pinned}
gh_repo=${APT_GITHUB_REPO:-holypandadev/RoninOS}

# <entry><TAB><kind><TAB><file name><TAB><url><TAB><sha256> for each source of each pinned version;
# kind "dsc": a Debian source package, whose files the .dsc names
list=$(python3 -I - "${VERSIONS_FILE:-$root/versions.toml}" "${KERNEL_FILE:-$root/kernel/kernel.toml}" <<'PY'
import re, sys, tomllib
data = tomllib.load(open(sys.argv[1], "rb"))
for kind, entries in data.items():
    for name, e in entries.items():
        if not isinstance(e, dict) or "source" not in e:
            continue
        entry = f"{kind}.{name}"
        src = e["source"]
        if src == "dsc":
            if kind != "deb":
                sys.exit(f'{entry}: source = "dsc" is for a [deb.*] entry')
            url = e["dsc"]
            print(entry, "dsc", url.rsplit("/", 1)[1], url, e["sha256"], sep="\t")
            continue
        if not isinstance(src, list):
            sys.exit(f"{entry}: source is a list of URLs, or \"dsc\" in a [deb.*] entry")
        pins = e.get("source_sha256", {})
        for tmpl in src:
            if "{" in tmpl and "version" not in e:
                sys.exit(f"{entry}: {tmpl}: a template needs the entry's version")
            v = e.get("version", "")
            url = tmpl.replace("{v3}", ".".join(v.split(".")[:3])).replace("{v1}", v.split(".")[0]).replace("{v}", v)
            m = re.match(r"https://github\.com/[^/]+/([^/]+)/archive/refs/tags/(.+)$", url)
            # a GitHub tag archive is named the way GitHub names its download: <repo>-<tag>
            file = f"{m.group(1)}-{m.group(2)}" if m else url.rsplit("/", 1)[1]
            if not re.fullmatch(r"[A-Za-z0-9._+-]+", file):
                sys.exit(f"file name GitHub would change: {file}")
            sha = pins.get(url, "")
            if not re.fullmatch(r"[0-9a-f]{64}", sha):
                sys.exit(f"{entry}: no pinned sha256 for {file} ({url}) in source_sha256")
            print(entry, "file", file, url, sha, sep="\t")
# the RoninOS kernel (GPL-2): kernel.org's release and CachyOS's tag it is built from; RoninOS's own
# changes (kernel/, tools/kernel/build.sh) are in this repository
k = tomllib.load(open(sys.argv[2], "rb"))
seen = set()
for part in ("linux", "cachyos", "base"):       # base: the release CachyOS's changes are taken from, often linux's own
    url = k[part]["url"]
    if url in seen:
        continue
    seen.add(url)
    print(f"kernel.{part}", "file", url.rsplit("/", 1)[1], url, k[part]["sha256"], sep="\t")
PY
) || die "cannot read versions.toml"
[ -n "$list" ] || die "no source listed in versions.toml"
if [ "${1:-}" = --list ]; then printf '%s\n' "$list"; exit 0; fi

work=$(mktemp -d "${TMPDIR:-/tmp}/roninos-sources.XXXXXX")
trap 'rm -rf "$work"' EXIT

case $target in
  local:*) site=${target#local:}; mkdir -p "$site"; have=$(ls "$site") ;;
  github)
    if ! gh release view sources -R "$gh_repo" >/dev/null 2>&1; then
      # a pre-release that is never "latest": every PC reads its updates from .../releases/latest/
      gh release create sources -R "$gh_repo" --prerelease --latest=false --title "Source code" --notes \
"Source code of the programs RoninOS ships as upstream binaries under a copyleft licence (fnm, matugen,
Zed, Firefox, PeaZip, and Helium in earlier batches), for every version RoninOS has shipped. Not used by apt." \
        || die "cannot create the release \"sources\""
    fi
    have=$(gh release view sources -R "$gh_repo" --json assets -q '.assets[].name') ;;
  *) die "unknown SOURCES_PUBLISH target: $target" ;;
esac

# <file> <url> <sha256>: downloads it into $work, and it must be the pinned file
fetch_checked() {
  local got
  "$fetch" "$2" "$work/$1" "$3" || die "cannot download $2"
  got=$(sha256sum < "$work/$1" | cut -c1-64)
  [ "$got" = "$3" ] || die "$1 ($2): sha256 $got, but $3 is pinned for it"
}
# The name GitHub keeps for a release asset: it turns ~ into a dot (as in tools/publish-apt.sh). Files
# are looked for and published under it; the .dsc still names them as Debian does.
kept() { printf '%s' "${1//\~/.}"; }
put() { # <file>, downloaded and checked
  local n; n=$(kept "$1")
  [ "$n" = "$1" ] || mv "$work/$1" "$work/$n"
  case $target in
    local:*) cp "$work/$n" "$site/$n" ;;
    github) gh release upload sources -R "$gh_repo" "$work/$n" || die "cannot upload $n" ;;
  esac
  rm -f "$work/$n"
  echo "published $n"
}
published() { grep -qxF "$(kept "$1")" <<<"$have"; }

while IFS=$'\t' read -r entry kind file url sum; do
  published "$file" && continue
  fetch_checked "$file" "$url" "$sum"
  if [ "$kind" = dsc ]; then
    # the files the .dsc lists, each checked against its sums; the .dsc itself last, so a source
    # package whose .dsc is there is there whole
    parts=$(python3 -I - "$work/$file" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
field = ""
for line in text.splitlines():
    if line and not line[0].isspace():
        field = line.split(":", 1)[0]
    elif field == "Checksums-Sha256" and line.strip():
        f = line.split()
        if len(f) != 3 or not re.fullmatch(r"[0-9a-f]{64}", f[0]) or not re.fullmatch(r"[A-Za-z0-9._+~-]+", f[2]):
            sys.exit(f"cannot read the line {line.strip()!r}")
        print(f[2], f[0], sep="\t")
PY
    ) || die "$file: cannot read its file list"
    [ -n "$parts" ] || die "$file: lists no files"
    while IFS=$'\t' read -r part psum; do
      published "$part" && continue
      fetch_checked "$part" "${url%/*}/$part" "$psum"
      put "$part"
    done <<<"$parts"
  fi
  put "$file"
done <<<"$list"
