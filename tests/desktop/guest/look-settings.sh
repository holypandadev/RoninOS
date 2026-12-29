#!/bin/bash
# look-settings.sh: what decides how GTK apps and the shell look, one per line: SET <schema> <key> <value>,
# FILE <path> <sum> [link], LINE <path> <key>=<value>
gs() { runuser -u tester -- env HOME=/home/tester XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus gsettings list-recursively "$1" 2>/dev/null; }
for schema in org.gnome.desktop.interface org.gnome.desktop.sound org.gnome.desktop.peripherals.mouse \
  org.gnome.desktop.wm.preferences org.gnome.settings-daemon.plugins.xsettings; do gs $schema | sort | sed 's/^/SET /'; done
cd /home/tester || exit 1
for f in .config/gtk-3.0/* .config/gtk-4.0/* .gtkrc-2.0 .config/gtkrc .config/gtkrc-2.0 .config/xsettingsd/* .config/fontconfig/* \
  .config/qt6ct/* .config/Trolltech.conf .icons/default/index.theme .local/share/icons/default/index.theme; do
  [ ! -f "$f" ] || echo "FILE $f $(sha256sum < "$f" | cut -c1-10)$([ ! -L "$f" ] || echo ' link')"
done
for f in .config/gtk-3.0/settings.ini .config/gtk-4.0/settings.ini; do [ ! -f $f ] || sed "s#^#LINE $f #" $f; done
