#!/bin/bash
# control.sh TEST CODE LOG: whether TEST, run with the published packages, failed as it has to (expected-failures.txt).
# A test that does not see the faults they have would say nothing by passing with the new ones. Ends with 0 or 1.
set -euo pipefail
test=${1:?} code=${2:?} log=${3:?} list=$(cd "$(dirname "$0")" && pwd)/expected-failures.txt
wrong=0 checks=0
[ "$code" = 1 ] || { echo "the test ended with $code, not with 1 (FAILED)"; wrong=1; }
while read -r name text; do
  [ "$name" = "$test" ] || continue
  checks=$((checks + 1))
  if grep '^FAIL ' "$log" | grep -qF -- "$text"; then echo "failed, as expected: $text"; else echo "did not fail: $text"; wrong=1; fi
done < "$list"
[ "$checks" -gt 0 ] || { echo "nothing is written about $test"; wrong=1; }
if [ "$wrong" = 0 ]; then echo "CONTROL AS EXPECTED"; else echo "CONTROL NOT AS EXPECTED"; exit 1; fi
