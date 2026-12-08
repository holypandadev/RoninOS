#!/usr/bin/env bats
# Mirrored upstream packages and the roninos-desktop meta package.

@test "mirror.sh refuses a .deb whose sha256 does not match" {
  src=$(mktemp -d); echo junk > "$src/x_1_amd64.deb"; out=$(mktemp -d)
  printf '[mirror.x]\nversion = "1"\nurl = "file://%s/x_1_amd64.deb"\nsha256 = "%064d"\n' "$src" 0 > "$out/versions.toml"
  VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch for x"* ]]
  [ ! -e "$out/debs/x_1_amd64.deb" ]
}

@test "mirror.sh copies a verified .deb unchanged" {
  src=$(mktemp -d); echo payload > "$src/x_1_amd64.deb"; out=$(mktemp -d)
  sum=$(sha256sum "$src/x_1_amd64.deb" | cut -d' ' -f1)
  printf '[mirror.x]\nversion = "1"\nurl = "file://%s/x_1_amd64.deb"\nsha256 = "%s"\n' "$src" "$sum" > "$out/versions.toml"
  VERSIONS_FILE="$out/versions.toml" run tools/mirror.sh --out "$out/debs"
  [ "$status" -eq 0 ]
  cmp "$src/x_1_amd64.deb" "$out/debs/x_1_amd64.deb"
}

# The rest needs every built package: DEBS=<dir>, run as root in the build container.
repo_setup() {
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  R=$(mktemp -d); chmod 755 "$R"; cp "$DEBS"/*.deb "$R"/
  (cd "$R" && dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null)
  echo "deb [trusted=yes] file:$R ./" > /etc/apt/sources.list.d/roninos-test.list
  # firmware and microcode live in non-free-firmware
  sed -i 's/^Components: main$/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources
  dpkg -i "$DEBS"/roninos-branding_*_all.deb >/dev/null
  apt-get update -qq
}

@test "installing roninos-desktop removes and downgrades nothing" {
  repo_setup
  run apt-get -s install roninos-desktop
  [ "$status" -eq 0 ]
  ! grep -q '^Remv' <<<"$output"
  # "Inst pkg [old] (new ...)": a downgrade has new < old
  while read -r pkg old new; do
    if dpkg --compare-versions "$new" lt "$old"; then echo "downgrade: $pkg $old -> $new"; return 1; fi
  done < <(sed -nE 's/^Inst ([^ ]+) \[([^]]+)\] \(([^ ]+) .*/\1 \2 \3/p' <<<"$output")
}

@test "the desktop stack comes from backports or RoninOS rebuilds of sid, the rest from trixie" {
  repo_setup
  cand() { apt-cache policy "$1" | awk '/Candidate:/{print $2}'; }
  for p in linux-image-amd64 mesa-vulkan-drivers quickshell; do
    [[ $(cand "$p") == *~bpo13* ]] || { echo "$p candidate $(cand "$p") is not from backports"; return 1; }
  done
  for p in hyprland libinput10 liblua5.5-0; do
    [[ $(cand "$p") == *~roninos13* ]] || { echo "$p candidate $(cand "$p") is not the RoninOS rebuild"; return 1; }
  done
  [[ $(cand coreutils) != *~bpo* ]]
  [[ $(cand kitty) != *~bpo* ]]
  [ "$(apt-cache policy roninde | awk '/Candidate/{print $2}')" != "(none)" ]
}

@test "roninos-desktop adds Flathub without network access" {
  repo_setup
  apt-get install -y -qq --no-install-recommends flatpak >/dev/null
  x=$(mktemp -d); dpkg-deb -x "$DEBS"/roninos-desktop_*_all.deb "$x"
  # no way out: any download attempt fails
  http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 flatpak remote-add --system --if-not-exists flathub "$x/usr/share/roninos/flathub.flatpakrepo"
  flatpak remotes --system | grep -q '^flathub'
}
