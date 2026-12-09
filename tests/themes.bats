#!/usr/bin/env bats
# roninos-themes: Hatter KDE icon themes and the Bibata Modern Classic cursors. Needs THEMES_DEB=<built .deb>.

setup() { [ -n "${THEMES_DEB:-}" ] && [ -f "$THEMES_DEB" ] || skip "THEMES_DEB not set"; }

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
