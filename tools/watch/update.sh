#!/bin/bash
# The daily check's first half (.github/workflows/watch.yml): look for a newer Mesa,
# firmware, Wayland ... in trixie-backports, a newer Nvidia driver in each branch and a new
# Firefox release, and write
# what changed into the tree (mirror lists, the apt gate, package versions and changelogs).
# The workflow then builds and tests RoninOS with it and publishes it only if every test passes.
#
#   tools/build/run.sh tools/watch/update.sh <dir with RoninOS .debs>
#   WATCH_ONLY=<part> ...      only that part: nvidia, nvidia-legacy, firefox or backports
#
# Prints a short Markdown summary of what changed (nothing when nothing did) to out/watch.md, and
# the name of each part that changed to out/watch-parts: a candidate that fails is tried again one
# part at a time (tools/watch/next-part.sh), so one bad part never holds back the others.
set -euo pipefail
debs=${1:?directory of RoninOS .debs}
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
mkdir -p out; : > out/watch.md; : > out/watch-parts; : > out/update-skipped.txt   # what could not be looked at
only=${WATCH_ONLY:-}
wanted() { [ -z "$only" ] || [ "$only" = "$1" ]; }

# A new top entry in a package's debian/changelog.
bump() { # <package dir> <new version> <text>
  local f=$1/debian/changelog name; name=$(head -n1 "$f" | cut -d' ' -f1)
  { printf '%s (%s) trixie; urgency=medium\n\n  * %s\n\n -- holypanda.dev <239265931+holypandadev@users.noreply.github.com>  %s\n\n' \
      "$name" "$2" "$3" "$(date -R)"; cat "$f"; } > "$f.new" && mv "$f.new" "$f"
}

# Nvidia: each branch follows its newest driver.
for b in "roninos-nvidia 13 nvidia-kernel-open-dkms" "roninos-nvidia-legacy 12 nvidia-kernel-dkms 580."; do
  read -r pkg deb kmod prefix <<<"$b"
  wanted "${pkg#roninos-}" || continue
  have=$(awk '/\/nvidia-driver_/{print $3; exit}' "packages/$pkg/mirror.list")
  # the newest one Flathub also has GL extensions for (Flatpak apps on Nvidia need them)
  want=$(tools/watch/nvidia-newest.sh "$deb" nvidia-driver "${prefix:-}") || { want=$have; echo "${pkg#roninos-}" >> out/update-skipped.txt; }
  if [ "$want" != "$have" ]; then
    # what the branch had stays while Nvidia still makes it (KEEP: tools/nvidia/closure.py)
    was=$(mktemp); cp "packages/$pkg/mirror.list" "$was"
    KEEP=$was tools/nvidia/make-list.sh "$deb" "$want" "$kmod" > "packages/$pkg/mirror.list"
    # the packages of it RoninOS patches are built from the file the new list names; a patch that no
    # longer applies fails the build, and the branch waits (an issue says so)
    while read -r p url sum v; do
      bump "packages/$p" "$v+roninos1" "Nvidia $v, with RoninOS's patches."
      sed -i "/^\[files\.$p\]\$/,/^\]/ { s/^version = .*/version = \"$v\"/; s|^  { url = .*, dest = |  { url = \"$url\", sha256 = \"$sum\", dest = | }" versions.toml
    done < <(sed -n 's/^# patched by RoninOS (packages\/\([^)]*\)): /\1 /p' "packages/$pkg/mirror.list")
    # 580's modules are built from the same file (packages/roninos-modules)
    if [ "$pkg" = roninos-nvidia-legacy ]; then
      read -r url sum v < <(grep "/${kmod}_" "packages/$pkg/mirror.list")
      sed -i "/^\[files\.roninos-modules\]\$/,/^\]/ { s/^version = .*/version = \"$v\"/; s|^  { url = .*, dest = \(\"fetched/$kmod\.deb\"\)|  { url = \"$url\", sha256 = \"$sum\", dest = \1| }" versions.toml
    fi
    bump "packages/$pkg" "${want%-*}" "Nvidia ${want%-*} driver (was ${have%-*}), built and tested by the daily check."
    echo "- Nvidia ($pkg): ${have%-*} → ${want%-*}" >> out/watch.md
    echo "${pkg#roninos-}" >> out/watch-parts
  fi
done

# Firefox: Mozilla's newest release, with its language packs. Out of reach, it waits for the next
# check. An index that cannot be trusted (not signed with Mozilla's key, not matching, older than the
# one already taken, or a list without the date of its index) holds only Firefox back, and so does a
# newest release older than the one RoninOS has: out/firefox-held.md, which the check puts in an issue.
if wanted firefox; then
  have=$(awk '/\/firefox_/{print $3; exit}' mirror/firefox.list)
  since=$(sed -n '1s/.* index of \([^ ]*\) .*/\1/p' mirror/firefox.list)
  new=$(mktemp); err=$(mktemp); rc=0
  if [ -z "$since" ]; then
    # without it an older index (a replayed one) could not be told apart (eighth audit, 16 Dec)
    { echo "Firefox stays at ${have%%~*}: mirror/firefox.list has no index date (its first line says"
      echo "\"index of <date>\"), so an older index from Mozilla could not be told apart."; echo
      echo "Make the list again with tools/firefox/make-list.sh in a pull request."; } > out/firefox-held.md
    rc=held
  else
    MOZILLA_NOT_BEFORE=$since tools/firefox/make-list.sh > "$new" 2> "$err" || rc=$?
  fi
  cat "$err" >&2
  want=$(awk '/\/firefox_/{print $3; exit}' "$new")
  if [ "$rc" = held ]; then
    :
  elif [ "$rc" = 3 ]; then
    echo "Firefox: Mozilla's repository did not answer, tried again on the next check" >&2
  elif [ "$rc" = 4 ]; then
    echo "Firefox: Mozilla served an index older than the one RoninOS has (a mirror behind?), tried again on the next check" >&2
  elif [ "$rc" != 0 ]; then
    { echo "Firefox stays at ${have%%~*}: what Mozilla's repository served could not be trusted."; echo
      sed 's/^/    /' "$err"; echo
      echo "Check Mozilla's announcements (a new signing key?) before changing tools/firefox/mozilla-repo.gpg."
    } > out/firefox-held.md
  elif [ -n "$want" ] && dpkg --compare-versions "$want" lt "$have"; then
    # Mozilla pulled a release: RoninOS keeps the one it has until a newer one is out
    { echo "Firefox stays at ${have%%~*}: the newest Firefox in Mozilla's index is ${want%%~*}, older than"
      echo "the ${have%%~*} RoninOS has. Mozilla may have pulled ${have%%~*}; RoninOS keeps it until a newer one is out."
    } > out/firefox-held.md
  else
    # checked and trusted: the check may close an open "Firefox held back"
    : > out/firefox-trusted
    v=${want%%~*}
    # the source code published for it (tools/publish-sources.sh) follows the upstream version, with
    # its sha256 from Mozilla's SHA256SUMS: publish-sources.sh publishes no source without one, and
    # the 800 MB source is not downloaded here
    src="https://archive.mozilla.org/pub/firefox/releases/$v/source/firefox-$v.source.tar.xz"
    if [ -n "$want" ] && [ "$want" != "$have" ]; then
      sum=$(curl -fsSL --retry 2 --max-time 60 "${MOZILLA_RELEASES:-https://archive.mozilla.org/pub/firefox/releases}/$v/SHA256SUMS" 2>/dev/null |
            awk -v f="source/firefox-$v.source.tar.xz" '$2 == f {print $1}' || true)
      if ! [[ $sum =~ ^[0-9a-f]{64}$ ]]; then
        echo "Firefox: the sha256 of its source code could not be read from Mozilla's SHA256SUMS; it stays at ${have%%~*} this time."
      else
        cp "$new" mirror/firefox.list
        sed -i "/^\[mirrorset\.firefox\]\$/,/^\[/ { s/^version = .*/version = \"$v\"/; s|^source_sha256 = .*|source_sha256 = { \"$src\" = \"$sum\" }| }" versions.toml
        echo "- Firefox: ${have%%~*} → $v" >> out/watch.md
        echo firefox >> out/watch-parts
      fi
    fi
  fi
  rm -f "$new" "$err"
fi

# trixie-backports: the newest of everything RoninOS takes from it.
wanted backports || { cat out/watch.md; exit 0; }
old=$(mktemp); cp mirror/backports.list "$old"
tools/stack/make-list.sh "$debs" >/dev/null
# the same packages in another order are no update: keep the committed file as it is
if tools/watch/same-list.sh "$old" mirror/backports.list; then cp "$old" mirror/backports.list; fi
if ! cmp -s "$old" mirror/backports.list; then
  diff <(grep -v '^#' "$old" | awk '{n=$1; sub(/.*\//,"",n); sub(/_.*/,"",n); print n, $3}' | sort -u) \
       <(grep -v '^#' mirror/backports.list | awk '{n=$1; sub(/.*\//,"",n); sub(/_.*/,"",n); print n, $3}' | sort -u) \
    | sed -nE 's/^> (.+) (.+)$/- \1 → \2/p' >> out/watch.md || true
  v=$(dpkg-parsechangelog -l packages/roninos-branding/debian/changelog -S Version)
  bump packages/roninos-branding "${v%.*}.$(( ${v##*.} + 1 ))" \
    "Newer graphics and firmware from trixie-backports, built and tested by the daily check."
  echo backports >> out/watch-parts
  # Hyprland's plugins load only in a Hyprland built with the same series of these libraries (its
  # hyprland-abi-* name is made of them): with a new one all three are other builds
  libs() { sed -nE 's/^[^#].*\/(lib(aquamarine|hyprutils|hyprgraphics|hyprcursor|hyprlang)-dev)_([0-9]+(\.[0-9]+)*)\.[0-9]+[-+%~].*/\1 \3/p' "$1" | sort; }
  if ! cmp -s <(libs "$old") <(libs mirror/backports.list); then tools/watch/upstream.py rebuild-hyprland; fi
fi
cat out/watch.md
