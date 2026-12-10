#!/usr/bin/env bats
# Boot the self-test ISO in QEMU. Needs SELFTEST_ISO=<iso>, qemu-system-x86_64 and ovmf.

setup() { [ -n "${SELFTEST_ISO:-}" ] || skip "set SELFTEST_ISO to a self-test ISO"; }

@test "the ISO boots with Secure Boot into the RoninOS desktop (DMS), opens an app and reports idle use" {
  run tests/vm/boot-test.sh "$SELFTEST_ISO" --secure-boot --out out/vm
  echo "$output"
  [ "$status" -eq 0 ]
  for k in used_mb shell_pss_mb hyprland_pss_mb cpu_pct_60s; do
    jq -e ".$k | numbers" out/vm/idle.json >/dev/null
  done
  # Both processes measured (not 0 from unreadable /proc files) and a real renderer named.
  jq -e '.shell_pss_mb > 0 and .hyprland_pss_mb > 0' out/vm/idle.json >/dev/null
  jq -e '.renderer | strings | . != "unknown" and . != "" and (test("EGL:|EXT_") | not)' out/vm/idle.json >/dev/null
  # Captures the self-test asked for: the terminal showing fastfetch, and RoninHub open.
  [ -s out/vm/shot-terminal.png ]
  [ -s out/vm/shot-roninhub.png ]
  [ -s out/vm/shot-files.png ]
  [ -s out/vm/shot-drawer.png ]
}

@test "a dead shell is reported as a failure" {
  run tests/vm/boot-test.sh "$SELFTEST_ISO" --break=shell --out out/vm-break-shell
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL shell"* ]]
}

@test "a missing compositor is reported as a failure" {
  run tests/vm/boot-test.sh "$SELFTEST_ISO" --break=hyprland --out out/vm-break-hyprland
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL hyprland"* ]]
}
