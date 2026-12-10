#!/usr/bin/env bats
# dms: Dux Modular Shell with danksearch and dgop, prebuilt by upstream. Needs DEBS=<dir with built .debs>.

setup() {
  [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  x=$(mktemp -d)
  for p in dms danksearch dgop; do dpkg-deb -x "$DEBS"/${p}_*_amd64.deb "$x"; done
}

@test "dms runs on trixie and is 2.1.2" {
  chmod 755 "$x"   # dms refuses to run as root: run it as nobody
  run setpriv --reuid=65534 --regid=65534 --clear-groups env HOME=/tmp "$x/usr/bin/dms" version
  [[ "$output" == *"2.1.2"* ]]
}

@test "the shell QML is installed without upstream's Go sources, packaging or tests" {
  [ -f "$x/usr/share/quickshell/dms/shell.qml" ]
  [ -d "$x/usr/share/quickshell/dms/DCommon" ]
  [ ! -e "$x/usr/share/quickshell/dms/core" ]
  [ ! -e "$x/usr/share/quickshell/dms/distro" ]
}

@test "the session unit, licences and helper binaries are there" {
  grep -q 'ExecStart=/usr/bin/dms run --session' "$x/usr/lib/systemd/user/dms.service"
  grep -q 'MIT License' "$x/usr/share/doc/dms/LICENSE"
  grep -q 'MIT License' "$x/usr/share/doc/danksearch/LICENSE"
  [ -x "$x/usr/bin/dsearch" ]; [ -x "$x/usr/bin/dgop" ]
  run "$x/usr/bin/dgop" --help
  [ "$status" -eq 0 ]
}

@test "dms depends on the quickshell that RoninOS ships and on its helpers" {
  d=$(dpkg-deb -f "$DEBS"/dms_*_amd64.deb Depends)
  [[ "$d" == *"quickshell (>= 0.3.0)"* ]]
  [[ "$d" == *danksearch* ]]; [[ "$d" == *dgop* ]]; [[ "$d" == *matugen* ]]
  # Qt's Wayland platform plugin: without it DMS aborts at start ("no Qt platform plugin")
  [[ "$d" == *qt6-wayland* ]]
}

@test "Settings shows the icon theme's settings icon (Hatter), not the DMS logo" {
  s="$x/usr/share/quickshell/dms/Services/AppSearchService.qml"
  block=$(sed -n '/"dms_settings": {/,/}/p' "$s")
  [[ "$block" == *'icon: "preferences-system"'* ]]
  [[ "$block" != *dmsLogoPath* ]]
  # the other built-in entries keep theirs
  sed -n '/"dms_notepad": {/,/}/p' "$s" | grep -q dmsLogoPath
}
