#!/usr/bin/env bats
# Firefox, the web browser (owner 2026-12-15: in place of Helium): copied from Mozilla's own apt
# repository into the RoninOS repository (tools/firefox/make-list.sh, [mirrorset.firefox]).

# A fake Mozilla repository served from files, signed with a throwaway key.
fake_repo() { # <firefox versions...>
  m=$(mktemp -d); export GNUPGHOME="$m/gnupg"; mkdir -m 700 "$GNUPGHOME"
  gpg --batch --quiet --passphrase '' --quick-gen-key 'fake mozilla <m@example.org>' default default never 2>/dev/null
  gpg --batch --quiet --export > "$m/key.gpg"
  mkdir -p "$m/repo/dists/mozilla/main/binary-amd64" "$m/repo/dists/mozilla/main/binary-all"
  : > "$m/amd64"; : > "$m/all"
  for v in "$@"; do
    printf 'Package: firefox\nVersion: %s\nArchitecture: amd64\nFilename: pool/mozilla/firefox_%s_amd64_aa.deb\nSHA256: %064d\n\n' "$v" "$v" 1 >> "$m/amd64"
    printf 'Package: firefox-beta\nVersion: %s\nArchitecture: amd64\nFilename: pool/mozilla/firefox-beta_%s_amd64_bb.deb\nSHA256: %064d\n\n' "999.0~b1" "999.0~b1" 2 >> "$m/amd64"
    for l in es-es fr; do
      printf 'Package: firefox-l10n-%s\nVersion: %s\nArchitecture: all\nDepends: firefox (= %s)\nFilename: pool/mozilla/firefox-l10n-%s_%s_all_cc.deb\nSHA256: %064d\n\n' "$l" "$v" "$v" "$l" "$v" 3 >> "$m/all"
    done
    printf 'Package: firefox-nightly-l10n-es-es\nVersion: %s\nArchitecture: all\nFilename: pool/mozilla/firefox-nightly-l10n-es-es_%s_all_dd.deb\nSHA256: %064d\n\n' "$v" "$v" 4 >> "$m/all"
  done
  cp "$m/amd64" "$m/repo/dists/mozilla/main/binary-amd64/Packages"
  cp "$m/all" "$m/repo/dists/mozilla/main/binary-all/Packages"
  sign
}

sign() { # the Release with the sha256 of each index, clearsigned as InRelease
  { echo 'Origin: fake'; [ -n "${NODATE:-}" ] || echo "Date: ${DATE:-Tue, 15 Dec 2026 23:07:24 UTC}"; echo 'SHA256:'
    for a in amd64 all; do
      f="$m/repo/dists/mozilla/main/binary-$a/Packages"
      echo " $(sha256sum "$f" | cut -d' ' -f1) $(stat -c %s "$f") main/binary-$a/Packages"
    done; } > "$m/Release"
  gpg --batch --quiet --yes --clearsign -o "$m/repo/dists/mozilla/InRelease" "$m/Release"
}

list() { MOZILLA_REPO="file://$m/repo" MOZILLA_KEYRING="$m/key.gpg" tools/firefox/make-list.sh "$@"; }

@test "the mirror list has Firefox and every language pack at the newest version, each with the sha256 of Mozilla's signed index" {
  fake_repo 161.0~build2 162.0.1~build1 162.0~build1
  run list
  echo "$output"; [ "$status" -eq 0 ]
  lines=$(grep -v '^#' <<<"$output")
  [ "$(wc -l <<<"$lines")" = 3 ]
  grep -qx "file://$m/repo/pool/mozilla/firefox_162.0.1~build1_amd64_aa.deb $(printf %064d 1) 162.0.1~build1" <<<"$lines"
  grep -qx "file://$m/repo/pool/mozilla/firefox-l10n-es-es_162.0.1~build1_all_cc.deb $(printf %064d 3) 162.0.1~build1" <<<"$lines"
  grep -q 'firefox-l10n-fr_162.0.1~build1' <<<"$lines"
  ! grep -q 'beta\|nightly' <<<"$lines" || false     # only the release channel
}

@test "an older Firefox can be asked for by its version" {
  fake_repo 161.0~build2 162.0~build1
  run list 161.0~build2
  [ "$status" -eq 0 ]
  [ "$(grep -vc '^#' <<<"$output")" = 3 ]
  ! grep -q '162.0' <<<"$output" || false
  run list 150.0~build1
  [ "$status" -ne 0 ]
}

@test "an index that is not signed with Mozilla's key, or does not match the signed sums, lists nothing" {
  fake_repo 162.0~build1
  # signed by someone else
  gpg --batch --quiet --passphrase '' --quick-gen-key 'other <o@example.org>' default default never 2>/dev/null
  gpg --batch --quiet --yes --local-user o@example.org --clearsign -o "$m/repo/dists/mozilla/InRelease" "$m/Release"
  run list
  [ "$status" -ne 0 ]
  [ -z "$(grep -v '^#' <<<"$output" | grep '\.deb')" ]
  # signed by Mozilla's key, but the index changed afterwards
  sign
  printf 'Package: firefox\nVersion: 999.0~build1\nArchitecture: amd64\nFilename: pool/mozilla/evil.deb\nSHA256: %064d\n\n' 9 >> "$m/repo/dists/mozilla/main/binary-amd64/Packages"
  run list
  [ "$status" -ne 0 ]
  ! grep -q evil <<<"$output" || false
  # sums added after the signature are not believed
  cp "$m/amd64" "$m/repo/dists/mozilla/main/binary-amd64/Packages"
  sign
  printf 'Package: firefox\nVersion: 999.0~build1\nArchitecture: amd64\nFilename: pool/mozilla/evil.deb\nSHA256: %064d\n\n' 9 >> "$m/repo/dists/mozilla/main/binary-amd64/Packages"
  f="$m/repo/dists/mozilla/main/binary-amd64/Packages"
  echo " $(sha256sum "$f" | cut -d' ' -f1) $(stat -c %s "$f") main/binary-amd64/Packages" >> "$m/repo/dists/mozilla/InRelease"
  run list
  [ "$status" -ne 0 ]
  ! grep -q evil <<<"$output" || false
}

@test "the key kept for Mozilla's repository is Mozilla's" {
  # fingerprint published at https://support.mozilla.org/kb/install-firefox-linux
  gpg --batch --show-keys --with-colons tools/firefox/mozilla-repo.gpg | awk -F: '/^fpr/{print $10; exit}' \
    | grep -qx 35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3
}

@test "Firefox is pinned like the other copied repositories, with its source code, and Helium is gone" {
  run python3 -I - <<'PY'
import tomllib
d = tomllib.load(open("versions.toml", "rb"))
f = d["mirrorset"]["firefox"]
assert f["list"] == "mirror/firefox.list", f
lines = [l.split() for l in open(f["list"]) if l.strip() and not l.startswith("#")]
assert any("/firefox_" in l[0] for l in lines), "no firefox in the list"
assert any("/firefox-l10n-es-es_" in l[0] for l in lines), "no Spanish language pack"
assert all(l[0].startswith("https://packages.mozilla.org/apt/pool/") and len(l[1]) == 64 for l in lines)
assert len({l[2] for l in lines}) == 1, "more than one version"
deb = lines[0][2]
assert f["version"] == deb.split("~")[0], (f["version"], deb)
assert f["source"] == ["https://archive.mozilla.org/pub/firefox/releases/{v}/source/firefox-{v}.source.tar.xz"]
assert "helium-bin" not in d.get("mirror", {})
PY
  echo "$output"; [ "$status" -eq 0 ]
  ! grep -q helium tools/watch/upstream.py || false
}

@test "Firefox is the web browser: RoninOS comes with it (removable, owner 18 Dec), it opens links and is pinned to the dock" {
  field() { sed -n "/^$1:/,/^[A-Z]/p" packages/roninos-desktop/debian/control | sed "s/^$1://" | grep -v '^[A-Z]' | tr ',' '\n' | sed 's/^ *//; s/ *$//'; }
  field Recommends | grep -qx firefox
  ! field Depends | grep -qx firefox || false
  grep -qx firefox live/config/package-lists/roninos.list.chroot
  ! field Depends | grep -q helium || false
  ! field Recommends | grep -q helium || false
  m=packages/roninos-desktop/files/mimeapps.list
  for t in x-scheme-handler/http x-scheme-handler/https text/html; do grep -qx "$t=firefox.desktop" $m; done
  [ "$(jq -r '.dockPins.dock[0]' packages/roninos-session/files/home/.local/state/dms/session.json)" = firefox ]
  ! grep -rqi --exclude=changelog helium packages/roninos-desktop packages/roninos-session/files/home/.local/state packages/roninhub/data || false
}

@test "the list records the date of Mozilla's index, and an index older than the one already taken is refused" {
  # audit 2026-12-16: nothing stopped an old, still validly signed index from being served again
  fake_repo 162.0~build1
  run list
  [ "$status" -eq 0 ]
  grep -q '^# Firefox 162.0~build1 from .* index of 2026-12-15T23:07:24Z ' <<<"$output"
  run env MOZILLA_NOT_BEFORE=2026-12-15T23:07:24Z bash -c "$(declare -f list); m=$m; list"
  [ "$status" -eq 0 ]
  DATE='Mon, 14 Dec 2026 10:00:00 UTC' sign
  run env MOZILLA_NOT_BEFORE=2026-12-15T23:07:24Z bash -c "$(declare -f list); m=$m; list"
  [ "$status" -eq 4 ]     # its own exit: a mirror behind is tried again, not taken for a changed key
  [[ "$output" == *"older than the one RoninOS has"* ]]
  ! grep -q '\.deb' <<<"$output" || false
}

@test "an index with no date, or a date to compare with that cannot be read, is refused" {
  # review of 16 Dec: date -d "" is today, and a bad MOZILLA_NOT_BEFORE switched the check off
  fake_repo 162.0~build1
  NODATE=1 sign
  run list
  [ "$status" -eq 1 ]; [[ "$output" == *"no readable date"* ]]
  sign
  run env MOZILLA_NOT_BEFORE=garbage bash -c "$(declare -f list); m=$m; list"
  [ "$status" -eq 1 ]; [[ "$output" == *"cannot read the date"* ]]
}

@test "Helium is gone from everything RoninOS ships and from its documents" {
  # audit 7 (16 Dec): titlebars.lua and the RoninHub concept still named it
  # what ships (packages, the live system, the mirror lists) and the documents that describe the
  # product now; the dated implementation plans are history, and one line says Helium is gone
  # only files git tracks: a local build leaves live/chroot and old file lists behind
  # the two lists of browsers a person may have installed name it among all the others
  run bash -c "git grep -niE 'helium|net\.imput' -- packages live mirror versions.toml docs \
    ':!packages/*/tests/*' ':!*/changelog' ':!docs/*-plan.md' ':!docs/*/*-plan.md' | grep -v 'is no longer shipped' \
    | grep -vE '^packages/roninos-session/files/(leave|home/.config/hypr/roninos/windows.lua):[0-9]+:.*[|]librewolf[|].*[|]helium[|]net|^packages/roninos-session/files/home/.config/hypr/roninos/windows.lua:[0-9]+: *[.][.] \"[|]opera[|].*[|]helium[|]net'"
  echo "$output"
  [ -z "$output" ]
}
