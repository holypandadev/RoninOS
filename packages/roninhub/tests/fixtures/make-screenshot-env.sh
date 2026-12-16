#!/bin/bash
# A small store for screenshots: a Flatpak installation with AppStream data for a dozen apps,
# a RoninOS apt list with three of them as .deb, and a dpkg status with Helium installed.
#   eval "$(tests/fixtures/make-screenshot-env.sh <dir>)"   # prints the RONINHUB_* exports
set -euo pipefail
dir=$(realpath -m "$1"); here=$(cd "$(dirname "$0")" && pwd)
inst="$dir/flatpak"; lists="$dir/lists"; active="$inst/appstream/flathub/x86_64/active"
mkdir -p "$active" "$lists" "$dir/state"
app() {  # id name summary category developer version
  cat <<X
  <component type="desktop-application">
    <id>$1</id><name>$2</name><summary>$3</summary>
    <description><p>$2: $3.</p></description>
    <project_license>GPL-3.0-or-later</project_license>
    <developer id="${1%.*}"><name>$5</name></developer>
    <categories><category>$4</category></categories>
    <launchable type="desktop-id">$1.desktop</launchable>
    <bundle type="flatpak">app/$1/x86_64/stable</bundle>
    <releases><release version="$6" timestamp="1764000000"/></releases>
  </component>
X
}
{
  echo '<?xml version="1.0" encoding="UTF-8"?>'
  echo '<components version="1.0" origin="flatpak">'
  app com.valvesoftware.Steam Steam "Launcher for the Steam software distribution service" Game "Valve" 1.0.0.85
  app org.blender.Blender Blender "Free and open source 3D creation suite" Graphics "Blender Foundation" 5.1
  app org.kde.krita Krita "Digital painting, creative freedom" Graphics "KDE" 5.3.1
  app com.visualstudio.code "Visual Studio Code" "Code editing. Redefined." Development "Microsoft" 1.107.0
  app org.libreoffice.LibreOffice LibreOffice "The LibreOffice productivity suite" Office "The Document Foundation" 25.8.3
  app com.discordapp.Discord Discord "Messaging, voice and video client" Chat "Discord Inc." 0.0.117
  app com.obsproject.Studio "OBS Studio" "Live streaming and video recording software" AudioVideo "OBS Project" 32.0.2
  app com.heroicgameslauncher.hgl "Heroic Games Launcher" "An open source launcher for Epic, GOG and Amazon games" Game "Heroic" 2.19.1
  app org.gimp.GIMP GIMP "Create images and edit photographs" Graphics "The GIMP team" 3.0.6
  app net.lutris.Lutris Lutris "Video game preservation platform" Game "Lutris" 0.5.19
  app com.usebottles.bottles Bottles "Run Windows software" Utility "Bottles Developers" 51.21
  app org.videolan.VLC VLC "VLC media player, the open-source multimedia framework" AudioVideo "VideoLAN" 3.0.21
  echo '</components>'
} > "$active/appstream.xml"
# RoninOS's lists are the ones signed with RoninOS's key: the test key stands for it here
cp "$here/signed/roninos_InRelease" "$lists/example.org_roninos_latest_InRelease"
cat > "$lists/example.org_roninos_latest_Components-amd64.yml" <<'X'
---
File: DEP-11
Version: '1.0'
Origin: roninos
---
Type: desktop-application
ID: org.blender.Blender.desktop
Package: blender
Name:
  C: Blender
Summary:
  C: Free and open source 3D creation suite
Categories:
  - Graphics
Releases:
  - version: '4.3.2'
    unix-timestamp: 1760000000
---
Type: desktop-application
ID: net.imput.helium
Package: helium
Name:
  C: Helium
Summary:
  C: Fast, private web browser
Categories:
  - Network
  - WebBrowser
Releases:
  - version: '140.0'
    unix-timestamp: 1760000000
---
Type: addon
ID: org.localsend.localsend_app
Package: localsend
Name:
  C: LocalSend
Summary:
  C: Share files with nearby devices
X
printf 'Package: helium\nStatus: install ok installed\nVersion: 140.0-1\n\nPackage: localsend\nStatus: install ok installed\nVersion: 1.17.0-1\n' > "$dir/status"
printf 'PRETTY_NAME="RoninOS 1.0"\n' > "$dir/os-release"
cat <<X
export RONINHUB_FLATPAK_INSTALLATION=$inst RONINHUB_APT_LISTS=$lists RONINHUB_DPKG_STATUS=$dir/status
export RONINHUB_RONINOS_KEYRING=$here/signed/roninos-test.pgp
export RONINHUB_STATE_DIR=$dir/state RONINHUB_OS_RELEASE=$dir/os-release RONINHUB_FEATURED=$here/../../data/featured.json
export XDG_CACHE_HOME=$dir/cache HOME=$dir/home XDG_CONFIG_HOME=$dir/config
X
