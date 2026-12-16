#!/usr/bin/env bats
# The tests themselves: every check in a test can fail it.

@test "no check in the middle of a test is an && list (bats only fails on the list's last part)" {
  # audit 10 (16 Dec): '[ -n "$r" ] && [ "$r" -lt "$w" ]' with r empty went on as if it passed
  run awk 'FNR == 1 { t = 0 } /^@test /{ t = 1 } /^}/{ t = 0; prev = "" ; next }
           t && prev != "" { print prev } { prev = "" }
           t && /^[ \t]+\[\[? [^#]*\]\]? && \[/ && !/\|\|/ { prev = FILENAME ":" FNR ": " $0 }' tests/*.bats
  echo "$output"
  [ -z "$output" ]
}
