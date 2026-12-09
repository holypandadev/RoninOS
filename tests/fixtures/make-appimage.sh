#!/bin/bash
# make-appimage.sh <file> [--no-squashfs|--type1] [--version V] [--update-info TEXT]
# A small type-2 AppImage for RoninHub's tests: an ELF "runtime" (a copy of /usr/bin/true marked
# AI\x02, with a .upd_info section when --update-info is given, as appimagetool writes it) followed
# by a squashfs holding AppRun, cool-app.desktop, cool-app.png, .DirIcon -> cool-app.png and 1 MiB
# of fixed data (so an update has parts that didn't change). AppRun only leaves a marker in
# /tmp/appimage-ran, so a test can tell whether anything ran it.
set -euo pipefail
out=$1; shift
mode= version=2.1 updinfo=
while [ $# -gt 0 ]; do
  case $1 in
    --no-squashfs|--type1) mode=$1 ;;
    --version) version=$2; shift ;;
    --update-info) updinfo=$2; shift ;;
    *) echo "make-appimage: unknown option $1" >&2; exit 64 ;;
  esac
  shift
done
work=$(mktemp -d); app=$work/AppDir; mkdir -p "$app"
here=$(cd "$(dirname "$0")" && pwd)
printf '#!/bin/sh\ntouch /tmp/appimage-ran\n' > "$app/AppRun"; chmod 755 "$app/AppRun"
cat > "$app/cool-app.desktop" <<DESK
[Desktop Entry]
Type=Application
Name=Cool App
Comment=A cool test app
Exec=AppRun %U
Icon=cool-app
Categories=Utility;
MimeType=text/plain;
X-AppImage-Version=$version
DESK
cp "$here/app-dummy/files/org.roninos.DummyApp.png" "$app/cool-app.png"
ln -s cool-app.png "$app/.DirIcon"
mkdir -p "$app/usr/share/cool-app"
# the same bytes in every version; mksquashfs is told not to compress, so they stay the same on disk
head -c 1048576 /dev/zero | tr '\0' 'r' > "$app/usr/share/cool-app/data"
cp /usr/bin/true "$work/runtime"
if [ -n "$updinfo" ]; then
  printf '%s' "$updinfo" > "$work/upd"; truncate -s 1024 "$work/upd"
  objcopy --add-section .upd_info="$work/upd" --set-section-flags .upd_info=noload,readonly "$work/runtime"
fi
# AppImage type 2 magic in the ELF header's padding bytes; type 1 for the "old kind" test
if [ "$mode" = --type1 ]; then printf 'AI\001' | dd of="$work/runtime" bs=1 seek=8 conv=notrunc status=none
else printf 'AI\002' | dd of="$work/runtime" bs=1 seek=8 conv=notrunc status=none; fi
if [ "$mode" = --no-squashfs ]; then
  cp "$work/runtime" "$out"
else
  mksquashfs "$app" "$work/fs.squashfs" -root-owned -noappend -quiet -noI -noD -noF -noX -mkfs-time 0 -all-time 0 >/dev/null
  cat "$work/runtime" "$work/fs.squashfs" > "$out"
fi
chmod 644 "$out"
rm -rf "$work"
