#!/bin/bash
# expected.sh VARIANT CODE LOG: whether run.sh ended with CODE and left in LOG just what the variant is known to give.
#   published: the published packages, where one click never changes the panel; that failure and no other
#   fixed:     the same with roninos-popout-grab.patch in dms, where it always does
# The ESC line, how many times a panel ignored Esc after a change, must be there; its number does not decide.
set -euo pipefail
variant=${1:?} code=${2:?} log=${3:?}
case $variant in
  published) want=1 panels="PANELS changes=12 failed=12 with-loop=12 doubtful=0" result="RESULT 1 failed: ['one click always changes the panel (12 of 12 did not)']" ;;
  fixed) want=0 panels="PANELS changes=12 failed=0 with-loop=0 doubtful=0" result="RESULT 0 failed: []" ;;
  *) echo "unknown variant: $variant"; exit 2 ;;
esac
got() { [ -f "$log" ] && grep "^$1 " "$log" || echo "no $1 line"; }
esc=$(got ESC)
if [[ $esc =~ ^ESC\ ignored=[0-9]+$ ]] && [ "$code" = "$want" ] && [ "$(got PANELS)" = "$panels" ] && [ "$(got RESULT)" = "$result" ]; then
  echo "AS EXPECTED for $variant, $esc"
else
  printf 'NOT AS EXPECTED for %s\n  wanted: %s, %s, %s, ESC ignored=<any>\n  got:    %s, %s, %s, %s\n' "$variant" "$want" "$panels" "$result" "$code" "$(got PANELS)" "$(got RESULT)" "$esc"
  exit 1
fi
