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

@test "no stale icon cache is shipped" {
  ! dpkg-deb -c "$THEMES_DEB" | grep -q 'icon-theme.cache' || false
}
