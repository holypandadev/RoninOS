#!/bin/bash
# make-flatpak-repo.sh <dir> [app-version]
# Builds <dir>/repo, a local unsigned OSTree repository with a tiny runtime
# (org.roninos.TestPlatform, busybox) and an app (org.roninos.TestApp) at the given version
# (default 1.0), with AppStream data, the way flatpak's own test suite builds test refs.
# Running it again with a new version adds a new commit of the app.
# ADDON=1 gives the app an add-on (org.roninos.TestApp.Plugin.extra) that goes with it, as VLC's do.
set -euo pipefail
dir=$1 version=${2:-1.0}
arch=$(flatpak --default-arch)
repo=$dir/repo
mkdir -p "$dir"
[ -d "$repo" ] || ostree init --mode=archive-z2 --repo="$repo"

if ! ostree --repo="$repo" rev-parse "runtime/org.roninos.TestPlatform/$arch/master" >/dev/null 2>&1; then
  rt=$(mktemp -d)
  mkdir -p "$rt/files/bin" "$rt/usr"
  cp /bin/busybox "$rt/files/bin/busybox"
  ln -s busybox "$rt/files/bin/sh"
  cat > "$rt/metadata" <<META
[Runtime]
name=org.roninos.TestPlatform
runtime=org.roninos.TestPlatform/$arch/master
sdk=org.roninos.TestPlatform/$arch/master
META
  flatpak build-export --runtime --files=files "$repo" "$rt" master >/dev/null
  rm -rf "$rt"
fi

app=$(mktemp -d)
mkdir -p "$app/files/bin" "$app/files/share/applications" "$app/files/share/app-info/xmls" "$app/export/share/applications"
printf '#!/bin/sh\necho TestApp %s\n' "$version" > "$app/files/bin/testapp"; chmod +x "$app/files/bin/testapp"
cat > "$app/metadata" <<META
[Application]
name=org.roninos.TestApp
runtime=org.roninos.TestPlatform/$arch/master
sdk=org.roninos.TestPlatform/$arch/master
command=testapp

[Context]
shared=network;
sockets=wayland;pulseaudio;
filesystems=xdg-download;
META
[ -z "${ADDON:-}" ] || cat >> "$app/metadata" <<META

[Extension org.roninos.TestApp.Plugin]
version=master
directory=plugins
subdirectories=true
no-autodownload=true
autodelete=true
META
cat > "$app/export/share/applications/org.roninos.TestApp.desktop" <<DESK
[Desktop Entry]
Type=Application
Name=Test App
Exec=testapp
Icon=org.roninos.TestApp
DESK
cat > "$app/files/share/app-info/xmls/org.roninos.TestApp.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<components version="0.8" origin="flatpak">
  <component type="desktop-application">
    <id>org.roninos.TestApp</id>
    <name>Test App</name>
    <summary>A small app for RoninHub's tests</summary>
    <description><p>Prints its version.</p></description>
    <project_license>GPL-3.0-or-later</project_license>
    <categories><category>Utility</category></categories>
    <launchable type="desktop-id">org.roninos.TestApp.desktop</launchable>
    <releases><release version="$version" timestamp="$(date +%s)"/></releases>
  </component>
</components>
XML
gzip -f "$app/files/share/app-info/xmls/org.roninos.TestApp.xml"
flatpak build-export "$repo" "$app" master >/dev/null
rm -rf "$app"
if [ -n "${ADDON:-}" ]; then
  add=$(mktemp -d); mkdir -p "$add/files" "$add/usr"; echo extra > "$add/files/extra"
  cat > "$add/metadata" <<META
[Runtime]
name=org.roninos.TestApp.Plugin.extra

[ExtensionOf]
ref=app/org.roninos.TestApp/$arch/master
META
  flatpak build-export --runtime --files=files "$repo" "$add" master >/dev/null
  rm -rf "$add"
fi
flatpak build-update-repo "$repo" >/dev/null
