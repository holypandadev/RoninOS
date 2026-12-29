#!/usr/bin/env bats
# The offline update: what runs at a restart into system-update.target.
load fakes
S=$BATS_TEST_DIRNAME/../../data/libexec/roninhub-offline-update
R=$BATS_TEST_DIRNAME/../../data/libexec/roninhub-boot-repair

setup() { setup_fakes; }
teardown() { rm -rf "$T"; }

@test "it removes /system-update before anything else, so a crash can't loop" {
  export APT_RC=100
  run "$S"
  [ ! -e "$RONINHUB_SYSTEM_UPDATE" ]
  [ "$(head -n1 "$LOG")" != "" ]
  ! grep -q "system-update" "$LOG"
}

@test "it installs the staged batch from the downloaded files only, then reboots" {
  run "$S"
  [ "$status" -eq 0 ]
  grep -qx 'dpkg --configure -a' "$LOG"
  grep -q "^apt-get -o Dir::State::Lists=$RONINHUB_STATE_DIR/staged-lists -o Dpkg::Options::=--force-confold -y --no-download --no-remove full-upgrade" "$LOG"
  [ "$(grep -n 'dpkg --configure' "$LOG" | cut -d: -f1)" -lt "$(grep -n '^apt-get' "$LOG" | cut -d: -f1)" ]
  [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
  [ "$(result)" = "ok" ]
  [ ! -e "$RONINHUB_STATE_DIR/staged" ]
}

@test "chosen updates: only the staged packages are installed, and what was automatic stays so" {
  printf 'libfoo1 2.0\nfoo 2.0\n' > "$RONINHUB_STATE_DIR/staged"
  echo install > "$RONINHUB_STATE_DIR/staged-command"
  export APT_AUTO="libfoo1"
  run "$S"
  [ "$status" -eq 0 ]
  grep -q "^apt-get -o Dir::State::Lists=$RONINHUB_STATE_DIR/staged-lists -o Dpkg::Options::=--force-confold -y --no-download --no-remove install --only-upgrade libfoo1 foo$" "$LOG"
  ! grep -q "full-upgrade" "$LOG"
  grep -qx "apt-mark showauto libfoo1 foo" "$LOG"
  grep -qx "apt-mark auto libfoo1" "$LOG"
  [ "$(grep -n '^apt-get' "$LOG" | cut -d: -f1)" -lt "$(grep -n '^apt-mark auto' "$LOG" | cut -d: -f1)" ]
  [ "$(result)" = "ok" ]
  [ ! -e "$RONINHUB_STATE_DIR/staged-command" ]
}

@test "chosen updates with nothing automatic among them: no apt-mark auto" {
  echo install > "$RONINHUB_STATE_DIR/staged-command"
  run "$S"
  grep -q -- "--no-remove install --only-upgrade linux-image-amd64 bash$" "$LOG"
  ! grep -q "^apt-mark auto" "$LOG"
}

@test "a staged command it doesn't know installs nothing and says so" {
  echo "remove" > "$RONINHUB_STATE_DIR/staged-command"
  run "$S"
  ! grep -q '^apt-get' "$LOG"
  result | grep -q "^failed	"
  [ ! -e "$RONINHUB_STATE_DIR/staged" ]
  [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
}

@test "too little free space: nothing installed, the batch stays, the result says why" {
  export FREE_KB=200000
  run "$S"
  ! grep -q '^apt-get' "$LOG"
  [ -s "$RONINHUB_STATE_DIR/staged" ]
  result | grep -q "^skipped	There wasn't enough free space"
  [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
}

@test "on battery under 30%: skipped; plugged in or above: installed" {
  mkdir -p "$RONINHUB_POWER_DIR/BAT0" "$RONINHUB_POWER_DIR/AC"
  echo Battery > "$RONINHUB_POWER_DIR/BAT0/type"; echo 20 > "$RONINHUB_POWER_DIR/BAT0/capacity"
  echo Mains > "$RONINHUB_POWER_DIR/AC/type"; echo 0 > "$RONINHUB_POWER_DIR/AC/online"
  run "$S"
  ! grep -q '^apt-get' "$LOG"
  result | grep -q "^skipped	The battery was low"
  : > "$LOG"; ln -sfn "$RONINHUB_STATE_DIR" "$RONINHUB_SYSTEM_UPDATE"
  echo 1 > "$RONINHUB_POWER_DIR/AC/online"
  run "$S"
  grep -q '^apt-get' "$LOG"
  [ "$(result)" = "ok" ]
}

@test "a failed install says so, keeps nothing staged and still reboots" {
  export APT_RC=100
  run "$S"
  result | grep -q "^failed	"
  [ ! -e "$RONINHUB_STATE_DIR/staged" ]
  [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
}

@test "a failed install never claims nothing changed, and still keeps a kernel whose driver did not build" {
  export APT_RC=100 NVIDIA=roninos-nvidia NEW_KERNEL=6.2.0-1 DKMS_OK=0   # it got as far as the new kernel
  run "$S"
  result | grep -q "^failed	"
  ! result | grep -q "kept working as before" || false
  result | grep -q "^failed	Part of the update couldn't be installed"
  grep -qx "grub-set-default gnulinux-advanced-abc>gnulinux-6.1.0-1-advanced-abc" "$LOG"   # no black screen
  result | grep -q "^kept-kernel	6.1.0-1	"
  [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
}

@test "/system-update set by another program (a firmware update): left to it, nothing installed here" {
  rm "$RONINHUB_SYSTEM_UPDATE"; mkdir -p "$T/fwupd"; ln -s "$T/fwupd" "$RONINHUB_SYSTEM_UPDATE"
  run "$S"
  [ "$status" -eq 0 ]
  [ -L "$RONINHUB_SYSTEM_UPDATE" ]                 # still there for its owner
  ! grep -q "^apt-get\|^systemctl reboot" "$LOG" || false
  [ -s "$RONINHUB_STATE_DIR/staged" ]               # our update waits for the next restart
}

@test "nothing staged: no install, a reboot" {
  rm "$RONINHUB_STATE_DIR/staged"
  run "$S"
  ! grep -q '^apt-get' "$LOG"
  [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
}

@test "new kernel with the NVIDIA driver built: nothing else to do" {
  export NVIDIA=roninos-nvidia NEW_KERNEL=6.2.0-1
  mkdir -p "$RONINHUB_MODULES_DIR/6.2.0-1/updates/dkms"
  # apt's hook builds it during the install
  sed -i 's|exit "\$APT_RC"|touch "$RONINHUB_MODULES_DIR/6.2.0-1/updates/dkms/nvidia.ko.xz"; exit "$APT_RC"|' "$BIN/apt-get"
  run "$S"
  ! grep -q '^dkms' "$LOG"
  ! grep -q '^grub-set-default' "$LOG"
  [ "$(result)" = "ok" ]
}

@test "new kernel without the driver: one dkms retry fixes it" {
  export NVIDIA=roninos-nvidia NEW_KERNEL=6.2.0-1 DKMS_OK=1
  run "$S"
  grep -qx 'dkms autoinstall -k 6.2.0-1' "$LOG"
  ! grep -q '^grub-set-default' "$LOG"
  [ "$(result)" = "ok" ]
}

@test "dkms fails for the new kernel: the previous kernel boots and the result says so" {
  export NVIDIA=roninos-nvidia-legacy NEW_KERNEL=6.2.0-1 DKMS_OK=0
  run "$S"
  [ "$(grep -c '^dkms autoinstall' "$LOG")" -eq 1 ]
  grep -qx "grub-set-default gnulinux-advanced-abc>gnulinux-6.1.0-1-advanced-abc" "$LOG"
  result | grep -qx "ok"
  result | grep -q "^kept-kernel	6.1.0-1	Your graphics driver isn't ready for the new system version yet; RoninOS kept the previous one."
  [ -f "$RONINHUB_STATE_DIR/kernel-kept" ]
}

@test "a driver kept at its version (apt-mark hold) is looked after as any other" {
  export NVIDIA=roninos-nvidia NVIDIA_WANTED=hold NEW_KERNEL=6.2.0-1 DKMS_OK=0
  run "$S"
  [ "$status" -eq 0 ]
  grep -q '^dkms autoinstall -k 6.2.0-1' "$LOG"
  grep -q '^grub-set-default gnulinux-advanced-abc>gnulinux-6.1.0-1-advanced-abc' "$LOG"
  result | grep -q '^kept-kernel	6.1.0-1	'
}

@test "a later update whose newest kernel has the driver boots the newest again" {
  export NVIDIA=roninos-nvidia
  echo 6.1.0-1 > "$RONINHUB_STATE_DIR/kernel-kept"
  mkdir -p "$RONINHUB_MODULES_DIR/6.3.0-1/updates/dkms"; touch "$RONINHUB_MODULES_DIR/6.3.0-1/updates/dkms/nvidia.ko"
  run "$S"
  grep -qx "grub-set-default 0" "$LOG"
  [ ! -e "$RONINHUB_STATE_DIR/kernel-kept" ]
}

# dpkg's records: what the repair reads first
records() { mkdir -p "$T/dpkg/updates"; printf 'Package: a\nStatus: %s\nVersion: 1\n\nPackage: b\nStatus: deinstall ok config-files\n\n' "$1" > "$T/dpkg/status"; export RONINHUB_DPKG_DIR=$T/dpkg; }

# the login screen waits for it at every start, and dpkg --audit reads every package's files (0.34 s, 22 Dec)
@test "boot repair: with every package whole it runs nothing, not even dpkg" {
  records "hold ok installed"
  run "$R"
  [ "$status" -eq 0 ]
  [ ! -s "$LOG" ]
}

@test "boot repair: a package after a power cut gets finished, whatever state it was left in" {
  export DPKG_AUDIT="The following packages are only half configured: bash"
  for st in "install ok half-configured" "install ok unpacked" "install reinstreq half-installed" "install ok triggers-pending" "install reinstreq installed"; do
    records "$st"; : > "$LOG"
    run "$R"
    [ "$status" -eq 0 ]
    grep -qx 'dpkg --configure -a' "$LOG" || { echo "nothing done for: $st"; false; }
    grep -qx 'apt-get -o Dpkg::Options::=--force-confold -y --no-download --no-remove --no-install-recommends -f install' "$LOG"
  done
}

@test "boot repair: records dpkg had not finished writing, or none, are never taken for whole" {
  export DPKG_AUDIT="something"
  records "install ok installed"; echo x > "$T/dpkg/updates/0001"
  run "$R"
  grep -qx 'dpkg --configure -a' "$LOG"
  : > "$LOG"; rm "$T/dpkg/status" "$T/dpkg/updates/0001"
  run "$R"
  grep -qx 'dpkg --audit' "$LOG"
}

# systemd's system-update-cleanup.service runs after system-update.target and reboots: the
# target must wait for the update, or the cleanup restarts the PC in the middle of it.
@test "the update unit holds system-update.target until it is done" {
  U=$BATS_TEST_DIRNAME/../../data/systemd/roninhub-offline-update.service
  grep -Eq '^Before=.*\bsystem-update\.target\b' "$U"
}
