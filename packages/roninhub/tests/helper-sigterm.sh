#!/bin/sh
# The real roninhub-helper binary and a real SIGTERM (what systemd sends at shutdown, KillMode=mixed):
# idle, it stops at once and cleanly (Fable 18 Dec: only the service's stopWhenIdle was tested, never
# the signal path in main.cpp). Run inside dbus-run-session; its bus stands in for the system bus.
#   helper-sigterm.sh <roninhub-helper>
set -eu
helper=$1
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
export DBUS_SYSTEM_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS"
export RONINHUB_DPKG=/bin/true RONINHUB_STATE_DIR="$W/state" RONINHUB_CATALOG_CACHE="$W/catalog"
mkdir -p "$W/state"
"$helper" 2> "$W/err" & pid=$!
i=0
until dbus-send --session --print-reply --dest=org.freedesktop.DBus / org.freedesktop.DBus.NameHasOwner \
    string:org.roninos.Hub1 2>/dev/null | grep -q 'boolean true'; do
  i=$((i + 1)); [ $i -lt 100 ] || { echo "FAIL: the helper never took its name"; cat "$W/err"; exit 1; }
  kill -0 $pid 2>/dev/null || { echo "FAIL: the helper ended"; cat "$W/err"; exit 1; }
  sleep 0.1
done
kill -TERM $pid
i=0
while kill -0 $pid 2>/dev/null; do
  i=$((i + 1)); [ $i -lt 50 ] || { echo "FAIL: still running 5 s after SIGTERM"; kill -9 $pid; exit 1; }
  sleep 0.1
done
rc=0; wait $pid || rc=$?
cat "$W/err"
[ $rc -eq 0 ] || { echo "FAIL: exit status $rc"; exit 1; }
grep -q 'stopping once the work running is done' "$W/err" || { echo "FAIL: SIGTERM did not go through the helper's own handler"; exit 1; }
echo "helper-sigterm: idle helper stopped cleanly on SIGTERM"
