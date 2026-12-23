#!/bin/bash
# RoninHub opened again while it is open: one window, whatever is asked and however soon.
# Usage (in its own D-Bus session): one-window.sh <roninhub>
set -eu
hub=$1
T=$(mktemp -d)
export HOME=$T XDG_CACHE_HOME=$T/cache XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/state
export QT_QPA_PLATFORM=offscreen
unset HYPRLAND_INSTANCE_SIGNATURE
# reading a .deb starts with dpkg-deb: what it is given says which files reached the window
mkdir "$T/bin"
printf '#!/bin/sh\nfor a; do case $a in *.deb) echo "$a" >>%s/read;; esac; done\nexit 2\n' "$T" >"$T/bin/dpkg-deb"
chmod +x "$T/bin/dpkg-deb"
export PATH=$T/bin:$PATH
trap 'kill $(jobs -p) 2>/dev/null || true; wait; rm -rf "$T"' EXIT

page() {
    dbus-send --session --print-reply=literal --dest=org.roninos.Hub /org/roninos/Hub \
        org.freedesktop.DBus.Properties.Get string:org.roninos.Hub string:Page 2>/dev/null | awk '{ print $2 }'
}
until_page() {
    for _ in $(seq 200); do [ "$(page || true)" = "$1" ] && return; sleep 0.05; done
    echo "the page is $(page || true), not $1" >&2
    return 1
}
until_read() {
    for _ in $(seq 200); do grep -qx "$1" "$T/read" 2>/dev/null && return; sleep 0.05; done
    echo "$1 never reached the window" >&2
    return 1
}
running() {
    n=0
    for pid in $(jobs -pr); do n=$((n + 1)); done
    echo $n
}

for f in one "two words" three; do printf "!<arch>\ndebian-binary   " >"$T/$f.deb"; done
"$hub" --page updates &
until_page updates
# a file: the open window takes it, the launch ends
timeout 20 "$hub" "$T/one.deb"
until_page file
until_read "$T/one.deb"
timeout 20 "$hub" --page library
until_page library
cd "$T"
timeout 20 "$hub" "two words.deb"
until_page file
until_read "$T/two words.deb"
[ "$(running)" = 1 ]
kill %1
wait %1 || true

# two launches at the same moment, neither open yet: one window, and it gets the file
"$hub" & "$hub" "$T/three.deb" &
until_page file
until_read "$T/three.deb"
for _ in $(seq 100); do [ "$(running)" = 1 ] && break; sleep 0.1; done
[ "$(running)" = 1 ]
