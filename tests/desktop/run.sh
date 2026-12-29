#!/bin/bash
# run.sh TEST LIST: one desktop test in a VM, in a container with /dev/kvm (.github/workflows/desktop-tests.yml).
# Needs /in/roninos.iso, /in/debs (the packages under test: exactly those of LIST, with its sums) and /out.
# LIST is a file of this folder, or any other with its whole path.
# Its last line is VERDICT GOOD, VERDICT FAILED or VERDICT NOT MEASURED, and it ends with 0, 1 or 3.
set -euo pipefail
test=${1:?test} here=$(cd "$(dirname "$0")" && pwd); list=${2:?list of packages}; export PYTHONDONTWRITEBYTECODE=1
case $list in /*) ;; *) list=$here/$list ;; esac
step() { echo "== $* ($(date -u '+%H:%M:%S') UTC)"; }
room() { echo "free disk, $1: $(df -BM --output=avail /w | tail -n 1 | tr -d ' ')"; }
# Whatever stops this script half way has measured nothing: only the end below says otherwise.
verdict="NOT MEASURED" why="stopped half way"
last() {
  trap - EXIT
  [ ! -d /w ] || room "at the end"
  case $verdict in
    GOOD) echo "VERDICT GOOD"; exit 0 ;;
    FAILED) echo "VERDICT FAILED"; exit 1 ;;
    *) echo "why: $why"; echo "VERDICT NOT MEASURED"; exit 3 ;;
  esac
}
trap last EXIT
stop() { why=$1; exit 3; }

step "what the test asks for is here"
for f in $(grep -rhoE '/mnt/guest/[A-Za-z0-9_-]+\.[a-z]+' "$here"/*.py "$here"/guest/* | sort -u); do
  [ -e "$here/guest/${f#/mnt/guest/}" ] || stop "missing: $f"
done
[ -e "$here/$test.py" ] && [ -s "$list" ] || stop "no such test or list: $test $list"
for tool in qemu-system-x86_64 qemu-img xorriso python3 $([ "$test" != identity ] || echo tesseract); do
  command -v "$tool" > /dev/null || stop "missing: $tool"
done
[ -w /dev/kvm ] || stop "no /dev/kvm"
mkdir -p /w/guest/debs /out; room "at the start"; echo "cores: $(nproc)"
cp "$here"/guest/* /w/guest/; cp /in/debs/*.deb /w/guest/debs/ || stop "no packages"
(cd /w/guest/debs && sha256sum -c --strict --quiet "$list") || stop "the packages are not those of the list"
[ "$(find /w/guest/debs -name '*.deb' | wc -l)" = "$(wc -l < "$list")" ] || stop "packages that are not in the list"

ISO_SHA256=$(sha256sum < /in/roninos.iso | cut -d' ' -f1); export ISO_SHA256
echo "ISO sha256 $ISO_SHA256"

step "installing RoninOS"
rc=0; timeout 1800 python3 -u "$here/install.py" /in/roninos.iso /w/disk || rc=$?
find /w/disk -name 'install-*' -exec cp {} /out/ \;
[ "$rc" = 0 ] || stop "RoninOS was not installed ($rc)"

step "$test"
rc=0; timeout 7200 python3 -u "$here/$test.py" /w/disk/disk.qcow2 /w/disk/vars.fd /w/guest /out > /out/test.log 2>&1 || rc=$?
grep -vE '^( {3}|VERDICT )' /out/test.log | cut -c1-300 || true
step "ended with $rc"
# how it ended, its last line and its RESULT line have to say the same; without them it stopped half way
result=$(grep '^RESULT' /out/test.log | tail -n 1 || true) said=$(tail -n 1 /out/test.log)
case "$rc:$said:$result" in
  "0:VERDICT GOOD:RESULT 0 failed"*) verdict=GOOD ;;
  "1:VERDICT FAILED:RESULT 0 failed"*) stop "the test ended with 1 and no check failed" ;;
  "1:VERDICT FAILED:RESULT "*) verdict=FAILED ;;
  *) stop "$(grep -E '^(STOPPED|NOT READ)' /out/test.log | tail -n 1 | grep . || echo "the test did not finish ($rc)")" ;;
esac
