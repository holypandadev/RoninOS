#!/usr/bin/env bats
# Boot the self-test ISO in QEMU. Needs SELFTEST_ISO=<iso>, qemu-system-x86_64 and ovmf.

setup() { [ -n "${SELFTEST_ISO:-}" ] || skip "set SELFTEST_ISO to a self-test ISO"; }

@test "the ISO boots into the RoninOS desktop (DMS), opens an app and reports idle use" {
  run tests/vm/boot-test.sh "$SELFTEST_ISO" --out out/vm
  echo "$output"
  [ "$status" -eq 0 ]
  for k in used_mb shell_pss_mb hyprland_pss_mb cpu_pct_60s; do
    jq -e ".$k | numbers" out/vm/idle.json >/dev/null
  done
  # Both processes measured (not 0 from unreadable /proc files) and a real renderer named.
  jq -e '.shell_pss_mb > 0 and .hyprland_pss_mb > 0' out/vm/idle.json >/dev/null
  jq -e '.renderer | strings | . != "unknown" and . != "" and (test("EGL:|EXT_") | not)' out/vm/idle.json >/dev/null
  # the kernel runs with CachyOS's settings: 1000 Hz and full preemption (proposal 2)
  jq -e '.kernel_hz >= 900 and .kernel_hz <= 1100' out/vm/idle.json >/dev/null
  jq -e '.preempt == "full"' out/vm/idle.json >/dev/null
  # what Debian's kernel carried as patches: WiFi regions load (their signature is one this kernel
  # knows) and links in shared folders are protected
  jq -e '.wifi_country == "US"' out/vm/idle.json >/dev/null
  jq -e '.protected_links == "1 1"' out/vm/idle.json >/dev/null
  jq -e '.sched_ext == "ok"' out/vm/idle.json >/dev/null
  # Captures the self-test asked for: the terminal showing fastfetch, and RoninHub open.
  [ -s out/vm/shot-terminal.png ]
  [ -s out/vm/shot-roninhub.png ]
  [ -s out/vm/shot-files.png ]
  [ -s out/vm/shot-drawer.png ]
}

@test "with Secure Boot on, the stick shows only the notice to turn it off, and its entries and keys do what it says (audit 21 Dec)" {
  run tests/vm/boot-test.sh "$SELFTEST_ISO" --secure-boot --out out/vm-secure-boot
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"RONINOS-SECURE-BOOT-MENU: PASS"* ]]
  for s in 1-menu 2-steps 3-menu-after-esc 5-firmware-settings; do [ -s "out/vm-secure-boot/sb-$s.png" ]; done
}

@test "a graphics driver that arrives while the splash shows gets its first order from the console, not the splash (owner 23 Dec: no signal)" {
  run tests/vm/boot-test.sh "$SELFTEST_ISO" --late-driver --out out/vm-late-driver
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"RONINOS-LATE-DRIVER: PASS"* ]]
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
