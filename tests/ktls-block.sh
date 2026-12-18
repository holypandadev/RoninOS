#!/bin/bash
# The kernel TLS block (packages/roninos-tuning/files/no-ktls.conf) against a real kernel's modules:
# a program asking for kernel TLS (TCP_ULP "tls") makes the kernel run "modprobe tcp-ulp-tls", which
# loads tls unless the block is there, and modules that need tls still load.
#
# 1. modprobe's own answer, whatever is loaded (CI 18 Dec: a runner had tls in use, and a test that
#    must unload it first could not run): --show-depends lists what it would load for the alias,
#    with no configuration (tls) and with the block alone (nothing), and for bonding, cxgb4 and nfp
#    with the block (tls with them).
# 2. A real load, when tls is not in use here: asking loads tls without the block, not with it.
#    When tls is in use, this part is said not to have run; part 1 has still proven both ways.
# As root (CI's runner). Usage: sudo tests/ktls-block.sh packages/roninos-tuning/files/no-ktls.conf
set -euo pipefail
conf=$(readlink -f "${1:?no-ktls.conf}")
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 2; }
modinfo tls >/dev/null 2>&1 || { echo "this kernel has no tls module: nothing to prove" >&2; exit 1; }
modinfo -F alias tls | grep -qx tcp-ulp-tls || { echo "FAIL: tls is not the module for tcp-ulp-tls here" >&2; exit 1; }
W=$(mktemp -d); mkdir -p "$W/none" "$W/block"; cp "$conf" "$W/block/"
trap 'rm -rf "$W"; rm -f /etc/modprobe.d/zz-roninos-no-ktls.conf' EXIT
would() { modprobe -C "$W/$1" --show-depends "$2" 2>/dev/null | grep -c '/tls\.ko' || true; }

# 1. modprobe's answer
[ "$(would none tcp-ulp-tls)" -ge 1 ] || { echo "FAIL: without the block, modprobe would not load tls for tcp-ulp-tls (the check proves nothing)"; exit 1; }
echo "without the block: modprobe would load tls for tcp-ulp-tls"
[ "$(would block tcp-ulp-tls)" -eq 0 ] || { echo "FAIL: with the block, modprobe would load tls for tcp-ulp-tls"; exit 1; }
echo "with the block: modprobe would not load tls for tcp-ulp-tls"
for m in bonding cxgb4 nfp; do
  modinfo -F depends "$m" 2>/dev/null | tr ',' '\n' | grep -qx tls || continue
  [ "$(would block "$m")" -ge 1 ] || { echo "FAIL: with the block, $m (which needs tls) would not load tls"; exit 1; }
  echo "with the block: $m, which needs tls, would load it"
  dep=1
done
[ -n "${dep:-}" ] || echo "no module here needs tls: that half was not checked"

# 2. a real load, when tls can be let go
ask() { python3 -c "import socket; socket.socket().setsockopt(6, 31, b'tls')" 2>/dev/null || true; sleep 1; }
# RONINOS_PROC_MODULES: another list of loaded modules, to try the "tls in use" path (/proc cannot
# be faked in a container)
loaded() { grep -q '^tls ' "${RONINOS_PROC_MODULES:-/proc/modules}"; }
rm -f /etc/modprobe.d/zz-roninos-no-ktls.conf
modprobe -r tls 2>/dev/null || true
if loaded; then
  echo "tls is in use here (refcount $(cat /sys/module/tls/refcnt 2>/dev/null || echo ?)): the real load was not tried this time; modprobe's answer above stands"
else
  ask
  loaded || { echo "FAIL: without the block, asking did not load tls (the probe proves nothing)"; exit 1; }
  echo "without the block: asking loads tls"
  modprobe -r tls
  cp "$conf" /etc/modprobe.d/zz-roninos-no-ktls.conf
  ask
  if loaded; then echo "FAIL: with the block, tls loaded"; exit 1; fi
  echo "with the block: tls does not load"
  for m in bonding cxgb4 nfp; do
    modinfo -F depends "$m" 2>/dev/null | tr ',' '\n' | grep -qx tls || continue
    modprobe "$m" || { echo "FAIL: with the block, $m (which needs tls) does not load"; exit 1; }
    echo "with the block: $m, which needs tls, loads"
    modprobe -r "$m" tls 2>/dev/null || true
  done
fi
echo "ktls block: all checks passed"
