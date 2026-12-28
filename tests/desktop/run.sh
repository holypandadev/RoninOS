#!/bin/bash
# run.sh TEST: one desktop test in a VM, in a container with /dev/kvm (.github/workflows/desktop-tests.yml).
# Needs /in/roninos.iso, /in/debs (the packages under test, as listed in packages.txt) and /out.
# Ends with 0 when all is good, 1 when a check failed, and 3 when the test could not measure.
set -euo pipefail
test=${1:?test} here=$(cd "$(dirname "$0")" && pwd); export PYTHONDONTWRITEBYTECODE=1
step() { echo "== $* ($(date -u '+%H:%M:%S') UTC)"; }

step "what the test asks for is here"
for f in $(grep -rhoE '/mnt/guest/[A-Za-z0-9_-]+\.[a-z]+' "$here"/*.py | sort -u); do
  [ -e "$here/guest/${f#/mnt/guest/}" ] || { echo "missing: $f"; exit 3; }
done
mkdir -p /w/guest/debs /out; cp "$here"/guest/* /w/guest/; cp /in/debs/*.deb /w/guest/debs/
(cd /w/guest/debs && sha256sum -c --strict --quiet "$here/packages.txt")
[ "$(find /w/guest/debs -name '*.deb' | wc -l)" = "$(wc -l < "$here/packages.txt")" ] || { echo "packages that are not in the list"; exit 3; }

step "installing RoninOS"
rc=0; timeout 1800 python3 -u "$here/install.py" /in/roninos.iso /w/disk || rc=$?
find /w/disk -name 'install-*' -exec cp {} /out/ \;
[ "$rc" = 0 ] || { echo "RoninOS was not installed ($rc)"; exit 3; }

step "$test"
rc=0; timeout 3600 python3 -u "$here/$test.py" /w/disk/disk.qcow2 /w/disk/vars.fd /w/guest /out > /out/test.log 2>&1 || rc=$?
grep -vE '^ {3}' /out/test.log | cut -c1-300 || true
step "ended with $rc"
# without its last line the test stopped half way, whatever it returned
grep -q '^RESULT' /out/test.log || exit 3
exit "$rc"
