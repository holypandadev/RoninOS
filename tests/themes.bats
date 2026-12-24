#!/usr/bin/env bats
# roninos-themes: Hatter KDE icon themes and the Bibata Modern Classic cursors.
# Needs DEBS=<dir with built .debs> (as CI runs it) or THEMES_DEB=<built .deb>.

setup() {
  # CI sets DEBS only: this file was skipped whole until 2026-12-13 (audit)
  [ -n "${THEMES_DEB:-}" ] || [ -z "${DEBS:-}" ] || THEMES_DEB=$(ls "$DEBS"/roninos-themes_*_all.deb 2>/dev/null | head -n 1)
  [ -n "${THEMES_DEB:-}" ] || [ -n "${DEBS:-}" ] || skip "set DEBS to a directory of built packages"
  [ -f "$THEMES_DEB" ] || { echo "no roninos-themes package in $DEBS"; false; }
}

@test "the package holds the Hatter KDE icon themes" {
  list=$(dpkg-deb -c "$THEMES_DEB")
  grep -q ' ./usr/share/icons/Hatter-kde-dark/index.theme$' <<<"$list"
  grep -q ' ./usr/share/icons/Hatter-kde/index.theme$' <<<"$list"
}

@test "the package holds the Bibata Modern Classic cursors" {
  list=$(dpkg-deb -c "$THEMES_DEB")
  grep -q ' ./usr/share/icons/Bibata-Modern-Classic/index.theme$' <<<"$list"
  grep -q ' ./usr/share/icons/Bibata-Modern-Classic/cursors/left_ptr' <<<"$list"
}

@test "both licences and authors files are in the doc directory" {
  list=$(dpkg-deb -c "$THEMES_DEB")
  for f in COPYING.Hatter AUTHORS.Hatter COPYING.Bibata AUTHORS.Bibata copyright; do
    grep -Eq " ./usr/share/doc/roninos-themes/$f(\.gz)?\$" <<<"$list" || { echo "missing $f"; false; }
  done
}

@test "the dark theme inherits the KDE base theme" {
  dpkg-deb --fsys-tarfile "$THEMES_DEB" | tar -xO ./usr/share/icons/Hatter-kde-dark/index.theme | grep -q '^Inherits=Hatter-kde'
}

@test "the full bin is a picture like the empty one, in the size the dock asks for (owner 23 Dec: a white line drawing)" {
  x=$(mktemp -d); dpkg-deb -x "$THEMES_DEB" "$x"
  for t in Hatter-kde Hatter-kde-dark; do
    grep -A6 '^\[places/scalable\]' "$x/usr/share/icons/$t/index.theme" | grep -q '^Type=Scalable'
    for i in user-trash user-trash-full; do
      f="$x/usr/share/icons/$t/places/scalable/$i.svg"
      [ -s "$f" ] || { echo "$t has no big $i"; false; }
      [ "$(grep -oE '#[0-9a-fA-F]{6}' "$f" | sort -u | wc -l)" -ge 5 ] || { echo "$t: $i has no colours"; false; }
    done
  done
}

@test "no stale icon cache is shipped" {
  ! dpkg-deb -c "$THEMES_DEB" | grep -q 'icon-theme.cache' || false
}

@test "GTK accepts the icon caches: one name with a space spoils those of the three Hatter themes" {
  dpkg-deb -x "$THEMES_DEB" "$BATS_TEST_TMPDIR/t"
  # renamed, not lost (that GTK takes the caches is checked as the package is built)
  for n in designer photo publisher; do
    [ -s "$BATS_TEST_TMPDIR/t/usr/share/icons/Hatter-kde/apps/scalable/affinity-$n.svg" ] || { echo "no affinity-$n"; false; }
  done
  bad=$(find "$BATS_TEST_TMPDIR/t/usr/share/icons" -printf '%f\n' | LC_ALL=C grep -aP '[^\x21-\x7e]' || true)
  [ -z "$bad" ] || { echo "$bad"; false; }
}

@test "Bibata is the system's default cursor, for X11 apps that skip XCURSOR_THEME (owner 19 Dec: another cursor over Steam)" {
  [ "$(id -u)" = 0 ] || skip "installs the package: run as root in a container"
  # Debian's own default (adwaita-icon-theme) is registered at 90
  mkdir -p /usr/share/icons/Adwaita /usr/share/icons/default
  [ -e /usr/share/icons/Adwaita/cursor.theme ] || printf '[Icon Theme]\nInherits=Adwaita\n' > /usr/share/icons/Adwaita/cursor.theme
  update-alternatives --install /usr/share/icons/default/index.theme x-cursor-theme /usr/share/icons/Adwaita/cursor.theme 90 >/dev/null
  dpkg -i "$THEMES_DEB" >/dev/null
  [ "$(readlink -f /etc/alternatives/x-cursor-theme)" = /usr/share/icons/Bibata-Modern-Classic/cursor.theme ]
  # and X11's cursor library finds it there: Bibata's own file has Inherits="Bibata-Modern-Classic",
  # quoted, and libXcursor takes the quotes as part of the name, so it found nothing (audit 20 Dec)
  [ -e /usr/lib/x86_64-linux-gnu/libXcursor.so.1 ] || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends libxcursor1 python3 >/dev/null; }
  grep -qx 'Inherits=Bibata-Modern-Classic' /usr/share/icons/default/index.theme
  run env XCURSOR_PATH=/usr/share/icons python3 -c '
import ctypes
x = ctypes.CDLL("libXcursor.so.1"); x.XcursorLibraryLoadImage.restype = ctypes.c_void_p
print("found" if x.XcursorLibraryLoadImage(b"left_ptr", b"default", 24) else "missing")'
  [ "$output" = found ]
  # a choice made by hand is kept on upgrade
  update-alternatives --set x-cursor-theme /usr/share/icons/Adwaita/cursor.theme >/dev/null
  dpkg -i "$THEMES_DEB" >/dev/null
  [ "$(readlink -f /etc/alternatives/x-cursor-theme)" = /usr/share/icons/Adwaita/cursor.theme ]
  update-alternatives --auto x-cursor-theme >/dev/null
  # removed with the package
  dpkg -r roninos-themes >/dev/null
  [ "$(readlink -f /etc/alternatives/x-cursor-theme)" = /usr/share/icons/Adwaita/cursor.theme ]
}
