#!/bin/bash
# The kernel TLS block (packages/roninos-tuning/files/no-ktls.conf) against a real kernel, as root
# (CI's runner): a program asking for kernel TLS (TCP_ULP "tls") loads the module on demand, unless
# the block is there, and modules that need tls still load. The first half proves the probe can see
# a load; the second, that the block stops it. Usage: sudo tests/ktls-block.sh packages/roninos-tuning/files/no-ktls.conf
set -euo pipefail
conf=$1
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 2; }
ask() { python3 -c "import socket; socket.socket().setsockopt(6, 31, b'tls')" 2>/dev/null || true; sleep 1; }
loaded() { grep -q '^tls ' /proc/modules; }
modinfo tls >/dev/null 2>&1 || { echo "this kernel has no tls module: nothing to prove" >&2; exit 1; }
rm -f /etc/modprobe.d/zz-roninos-no-ktls.conf
modprobe -r tls 2>/dev/null || true
loaded && { echo "tls is in use here and cannot be unloaded" >&2; exit 1; }
ask
loaded || { echo "FAIL: without the block, asking did not load tls (the probe proves nothing)"; exit 1; }
echo "without the block: asking loads tls"
modprobe -r tls
cp "$conf" /etc/modprobe.d/zz-roninos-no-ktls.conf
trap 'rm -f /etc/modprobe.d/zz-roninos-no-ktls.conf' EXIT
ask
if loaded; then echo "FAIL: with the block, tls loaded"; exit 1; fi
echo "with the block: tls does not load"
# modules that need tls still load: the block only stops loading it on demand
for m in bonding cxgb4 nfp; do
  modinfo -F depends "$m" 2>/dev/null | tr ',' '\n' | grep -qx tls || continue
  modprobe "$m" || { echo "FAIL: with the block, $m (which needs tls) does not load"; exit 1; }
  echo "with the block: $m, which needs tls, loads"
  modprobe -r "$m" tls 2>/dev/null || true
  dep=1
done
[ -n "${dep:-}" ] || echo "no module here needs tls: that half was not checked"
echo "ktls block: all checks passed"
