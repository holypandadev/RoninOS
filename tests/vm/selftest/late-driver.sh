#!/bin/bash
# RoninOS VM self-test (only in self-test ISOs, with roninos.selftest.late-driver): the splash is on the
# firmware's screen when the card's own driver arrives, as on every PC with a graphics card (the ISO's
# initrd has no graphics drivers). Who gives the new card its first order? It must be the kernel's
# console, which sets the mode of every screen: nouveau stops for good (no signal, no installer) when
# it is the splash (owner's RTX 3080, 23 Dec 2026). The VM's card forgives it, so the order is what is read.
#   arrive : takes the firmware's screen away and loads the driver, as nouveau does by itself
#   verdict: RONINOS-LATE-DRIVER: PASS|FAIL <reason> on the serial console
set -u
out=/dev/ttyS0
say() { echo "$*" > "$out"; }

arrive() {
  sleep 1.5
  echo "roninos-late-driver: screen=$(cat /sys/class/graphics/fb0/name) splash=$(pidof plymouthd || echo none)" > /dev/kmsg
  dev=$(basename "$(readlink -f /sys/class/graphics/fb0/device)")
  echo "$dev" > /sys/class/graphics/fb0/device/driver/unbind
  modprobe bochs   # through load-graphics, as nouveau (live/build.sh gives it the same install line)
  echo "roninos-late-driver: driver in" > /dev/kmsg
}

verdict() {
  sleep 12   # the login screen has had its time
  log=$(dmesg | sed -n '/roninos-late-driver: screen=/,$p')
  first() { grep -n -m1 -E "$1" <<<"$log" | cut -d: -f1; }
  say "$(grep -E 'roninos-late-driver:|load-graphics:|mode changed|drm_open_helper.*plymouthd|frame buffer device' <<<"$log" | head -n 12)"
  gone=$(first 'load-graphics: bochs: splash alive: none') in=$(first 'load-graphics: bochs: driver in, status 0')
  mode=$(first 'mode changed') splash=$(first 'drm_open_helper.*comm="plymouthd"')
  # the test itself first: a splash that was not there, or a card it never took, proves nothing
  if ! grep -qE 'screen=EFI VGA splash=[0-9]+$' <<<"$log"; then say "RONINOS-LATE-DRIVER: FAIL the splash was not on the firmware's screen when the driver came"
  elif [ -z "$gone" ] || [ -z "$in" ]; then say "RONINOS-LATE-DRIVER: FAIL the driver came with the splash alive"
  elif [ -z "$splash" ]; then say "RONINOS-LATE-DRIVER: FAIL the splash never moved to the new card"
  elif [ -z "$mode" ] || [ "$mode" -gt "$splash" ]; then say "RONINOS-LATE-DRIVER: FAIL the splash took the new card before the console set its mode"
  elif ! systemctl is-active -q greetd; then say "RONINOS-LATE-DRIVER: FAIL no login screen after it"
  else say "RONINOS-LATE-DRIVER: PASS"; fi
}
"$1"
