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
  grep -q "^apt-get -o APT::Status-Fd=3 -o Dir::State::Lists=$RONINHUB_STATE_DIR/staged-lists -o Dpkg::Options::=--force-confold -y --no-download --no-remove full-upgrade" "$LOG"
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
  grep -q "^apt-get -o APT::Status-Fd=3 -o Dir::State::Lists=$RONINHUB_STATE_DIR/staged-lists -o Dpkg::Options::=--force-confold -y --no-download --no-remove install --only-upgrade libfoo1 foo$" "$LOG"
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

# The owner's design (8 Dec): "Installing updates — Don't turn off your PC" and the progress.
# Until then the screen showed only the logo.
@test "the screen says what is going on, from the start to the restart" {
  export APT_STATUS='pmstatus:dpkg-exec:0.0000:Running dpkg
pmstatus:bash:42.8571:Unpacking bash (amd64)'
  run "$S"
  [ "$status" -eq 0 ]
  [ "$(result)" = "ok" ]
  said > "$T/said"
  diff "$T/said" - <<'EOF'
Preparing the updates — Don't turn off your PC
Installing updates — Don't turn off your PC · 0%
Installing updates — Don't turn off your PC · 42%
Finishing the updates — Don't turn off your PC
Restarting…
EOF
  [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
  ! compgen -G "$T/roninhub-update.*" || false
}

@test "the percentage never goes back, and the end is never a 100% that stays there" {
  # a trigger adds steps to apt's total, and its percentage falls
  export APT_STATUS='pmstatus:dpkg-exec:0.0000:Running dpkg
pmstatus:bash:9.0909:Unpacking bash (amd64)
pmstatus:bash:63.6364:Configuring bash (amd64)
pmstatus:man-db:41.6667:Running post-installation trigger man-db
dlstatus:1:88.0000:not what is being installed
pmerror:bash:90.0000:not progress
pmstatus:man-db:75.0000:Running post-installation trigger man-db
pmstatus:man-db:99.5000:Installed man-db (amd64)
pmstatus:man-db:100.0000:Installed man-db (amd64)'
  run "$S"
  [ "$(result)" = "ok" ]
  said | grep -o '[0-9]*%' | tr -d % > "$T/percent"
  [ "$(wc -l < "$T/percent")" -ge 3 ]
  sort -n -u -c "$T/percent"
  [ "$(tail -n1 "$T/percent")" = 75 ]
  said | grep -A1 ' 75%' | grep -qx "Finishing the updates — Don't turn off your PC"
}

@test "a new kernel or a driver being built says that it takes a while" {
  export APT_STATUS='pmstatus:linux-image-6.2.0-1:50.0000:Configuring linux-image-6.2.0-1 (amd64)
pmstatus:nvidia-kernel-open-dkms:60.0000:Configuring nvidia-kernel-open-dkms (amd64)
pmstatus:bash:70.0000:Configuring bash (amd64)'
  run "$S"
  said | grep -qx "Installing updates — Don't turn off your PC · 50% · This step can take several minutes"
  said | grep -qx "Installing updates — Don't turn off your PC · 60% · This step can take several minutes"
  said | grep -qx "Installing updates — Don't turn off your PC · 70%"
}

@test "building the graphics driver again is said all the while it takes" {
  export NVIDIA=roninos-nvidia NEW_KERNEL=6.2.0-1 DKMS_OK=1 DKMS_TAKES=2.5 RONINHUB_SAY_AGAIN=1
  run "$S"
  [ "$(result)" = "ok" ]
  # from the start of dkms to its end only that text, again and again; then the next one, and no more of it.
  # Said beside dkms, so the first can come just before it or just after.
  driver="plymouth display-message --text=Preparing the graphics driver — Don't turn off your PC · This step can take several minutes"
  sed -n '/^dkms autoinstall/,/^dkms ends/p' "$LOG" | sed '1d;$d' > "$T/during"
  [ "$(grep -cxF "$driver" "$T/during")" -ge 2 ]
  ! grep -vxF "$driver" "$T/during" || false
  [ "$(sed -n '/^dkms ends/,$p' "$LOG" | sed -n 2p)" = "plymouth display-message --text=Finishing the updates — Don't turn off your PC" ]
  cp "$LOG" "$T/then"; sleep 1.5
  diff "$T/then" "$LOG"   # nothing of it is left running
}

@test "building the graphics driver doesn't wait for the screen, and ends as it ends" {
  printf '#!/bin/bash\necho "plymouth $*" >> "$LOG"\ncase "$*" in *driver*) sleep 2; echo "plymouth late" >> "$LOG" ;; esac\n' > "$BIN/plymouth"
  export NVIDIA=roninos-nvidia NEW_KERNEL=6.2.0-1 DKMS_OK=0 DKMS_TAKES=0.5
  run "$S"
  [ "$(grep -n '^dkms ends' "$LOG" | cut -d: -f1)" -lt "$(grep -n '^plymouth late' "$LOG" | cut -d: -f1)" ]
  result | grep -q "^kept-kernel	6.1.0-1	"
  [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
}

@test "no plymouth, one that fails, or nowhere to write the progress: installed as always" {
  for how in none fails nowhere; do
    setup_fakes
    case $how in
      none) export RONINHUB_PLYMOUTH=$T/none ;;
      fails) export SPLASH_RC=1 ;;
      nowhere) export RONINHUB_RUN_DIR=$T/none ;;
    esac
    run "$S"
    [ "$status" -eq 0 ]
    [ "$(result)" = "ok" ] || { echo "$how: $(result)"; false; }
    grep -q '^apt-get .*--no-remove full-upgrade' "$LOG"
    [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
    rm -rf "$T"
  done
}

# Until 29 Dec this wanted a single call: one that hung at the start silenced the screen for the whole update, and one
# late answer was enough. What matters is that apt runs and ends the same, and that all the calls together cost
# seconds: 4 at most each (3 and the kill), for the start, the end, the restart and the one apt's end finds under way.
@test "a plymouth that hangs from the start: apt ends as it ends, some seconds later" {
  printf '#!/bin/bash\necho asked >> "%s"\ntrap "" TERM\nwhile :; do sleep 0.2; done\n' "$T/asked" > "$BIN/plymouth"
  for rc in 0 100; do
    export APT_RC=$rc; : > "$LOG"; : > "$T/asked"
    echo 'bash 5.3' > "$RONINHUB_STATE_DIR/staged"; ln -sfn "$RONINHUB_STATE_DIR" "$RONINHUB_SYSTEM_UPDATE"
    export APT_STATUS='pmstatus:bash:42.8571:Unpacking bash (amd64)'
    SECONDS=0
    run "$S"
    [ "$status" -eq 0 ]
    [ "$SECONDS" -lt 25 ]
    [ "$(wc -l < "$T/asked")" -ge 3 ]
    [ "$(grep -c '^apt-get .*full-upgrade' "$LOG")" -eq 1 ]
    [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
    if [ "$rc" = 0 ]; then [ "$(result)" = "ok" ]; else result | grep -q "^failed	"; fi
  done
}

@test "a plymouth that hangs in the middle of the install: apt ends as it ends" {
  printf '#!/bin/bash\necho "plymouth $*" >> "$LOG"\ncase "$*" in *%%*) sleep 60 ;; esac\n' > "$BIN/plymouth"
  export APT_RC=100 APT_STATUS='pmstatus:bash:42.8571:Unpacking bash (amd64)'
  SECONDS=0
  run "$S"
  [ "$SECONDS" -lt 15 ]
  result | grep -q "^failed	Part of the update couldn't be installed"
  [ "$(said | tail -n1)" = "Restarting…" ]
  [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
}

# As plymouth itself changing in the middle of the update can leave it.
@test "a plymouth that dies in the middle of the install: the rest goes in as always" {
  printf '#!/bin/bash\necho "plymouth $*" >> "$LOG"\n[ "$(grep -c "^plymouth " "$LOG")" -le 2 ]\n' > "$BIN/plymouth"
  export NVIDIA=roninos-nvidia NEW_KERNEL=6.2.0-1 DKMS_OK=1
  export APT_STATUS='pmstatus:bash:20.0000:Unpacking bash (amd64)
pmstatus:plymouth:50.0000:Configuring plymouth (amd64)
pmstatus:bash:80.0000:Configuring bash (amd64)'
  for rc in 0 100; do
    export APT_RC=$rc; : > "$LOG"
    rm -rf "$RONINHUB_MODULES_DIR/6.2.0-1"
    echo 'bash 5.3' > "$RONINHUB_STATE_DIR/staged"; ln -sfn "$RONINHUB_STATE_DIR" "$RONINHUB_SYSTEM_UPDATE"
    run "$S"
    [ "$status" -eq 0 ]
    [ "$(said | sed -n 2p)" = "Installing updates — Don't turn off your PC · 20%" ]   # the last one it took
    [ "$(said | wc -l)" -gt 2 ]                                                        # and it was asked after that
    grep -qx 'dkms autoinstall -k 6.2.0-1' "$LOG"
    [ ! -e "$RONINHUB_STATE_DIR/staged" ]
    [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
    if [ "$rc" = 0 ]; then [ "$(result)" = "ok" ]; else result | grep -q "^failed	Part of the update couldn't be installed"; fi
  done
}

# Loading a graphics driver ends the splash and starts it again, and the new one has no text.
@test "the splash starts over during the install: the text comes back" {
  date +%s%N > "$T/t0"; export T RONINHUB_SAY_AGAIN=1
  # what is said in the first 1.5 s goes to a plymouth that is gone
  printf '#!/bin/bash\n[ $(( $(date +%%s%%N) - $(cat "$T/t0") )) -lt 1500000000 ] && exit 1\necho "plymouth $*" >> "$LOG"\n' > "$BIN/plymouth"
  export APT_STATUS="$(for i in 1 2 3 4 5 6 7 8 9 10 11 12; do echo 'pmstatus:linux-image-6:10.0:Unpacking'; done)"
  run "$S"
  [ "$(result)" = "ok" ]
  said | grep -q ' 10%'
}

# Killed, or ended by plymouth's own update: nobody else starts it again, and the screen stayed black or showed apt's lines.
@test "a splash that is gone is started again, and the text comes back" {
  export T RONINHUB_SAY_AGAIN=1
  # it dies at 20%, and is back when its service is started again
  printf '#!/bin/bash\necho "plymouth $*" >> "$LOG"\n[ -e "$T/dead" ] && exit 1\ncase "$*" in *" 20%%"*) [ -e "$T/once" ] || touch "$T/dead" "$T/once" ;; esac\necho "$*" >> "$T/seen"\n' > "$BIN/plymouth"
  printf '#!/bin/bash\n[ ! -e "$T/dead" ]\n' > "$BIN/pidof"
  printf '#!/bin/bash\necho "systemctl $*" >> "$LOG"\ncase "$*" in *plymouth-start*) rm -f "$T/dead" ;; esac\n' > "$BIN/systemctl"
  export APT_STATUS="$(for i in 20 20 20 20 20 20 20 50 50 50 50 50 50 50 50; do echo "pmstatus:bash:$i.0:Unpacking"; done)"
  run "$S"
  [ "$(result)" = "ok" ]
  [ "$(grep -cx 'systemctl --no-block restart plymouth-start.service' "$LOG")" -eq 1 ]
  grep -q ' 50%$' "$T/seen"
  [ "$(tail -n1 "$T/seen")" = "display-message --text=Restarting…" ]
  [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
}

@test "a splash that never comes back is asked for a few times and no more, and never at the restart" {
  export RONINHUB_REOPEN_AGAIN=0 RONINHUB_SAY_AGAIN=0 SPLASH_RC=1 SPLASH_ALIVE=0
  export APT_STATUS="$(for i in 10 20 30 40 50 60; do echo "pmstatus:bash:$i.0:Unpacking"; done)"
  run "$S"
  [ "$(result)" = "ok" ]
  n=$(grep -c '^systemctl --no-block restart plymouth-start.service$' "$LOG")
  [ "$n" -ge 2 ] && [ "$n" -le 7 ]   # five beside apt, one before and one after
  [ "$(tail -n2 "$LOG" | head -n1)" != "systemctl --no-block restart plymouth-start.service" ]
  [ "$(tail -n1 "$LOG")" = "systemctl reboot" ]
}

# It may not start until the rest of plymouth's update is in: the tries must not be over before that.
@test "a splash that can't start yet is not asked for again at once" {
  export RONINHUB_SAY_AGAIN=0 SPLASH_RC=1 SPLASH_ALIVE=0
  export APT_STATUS="$(for i in 10 20 30 40 50 60; do echo "pmstatus:bash:$i.0:Unpacking"; done)"
  run "$S"
  [ "$(result)" = "ok" ]
  n=$(grep -c '^systemctl --no-block restart plymouth-start.service$' "$LOG")
  [ "$n" -ge 1 ] && [ "$n" -le 3 ]   # one before apt, one beside it, one after
}

@test "a splash that is there and doesn't answer is not started again" {
  export SPLASH_RC=1 APT_STATUS='pmstatus:bash:42.8571:Unpacking bash (amd64)'
  run "$S"
  [ "$(result)" = "ok" ]
  ! grep -q 'plymouth-start' "$LOG" || false
}

@test "a first message that isn't answered in time doesn't take the percentage away" {
  export T
  printf '#!/bin/bash\ncase "$*" in *Preparing*) sleep 60 ;; esac\necho "plymouth $*" >> "$LOG"\n' > "$BIN/plymouth"
  export APT_STATUS='pmstatus:bash:20.0000:Unpacking bash (amd64)
pmstatus:bash:60.0000:Configuring bash (amd64)'
  run "$S"
  [ "$(result)" = "ok" ]
  said > "$T/said"
  diff "$T/said" - <<'EOF'
Installing updates — Don't turn off your PC · 20%
Installing updates — Don't turn off your PC · 60%
Finishing the updates — Don't turn off your PC
Restarting…
EOF
}

@test "one late answer doesn't leave the percentage still until the end" {
  export T RONINHUB_SAY_AGAIN=1
  printf '#!/bin/bash\ncase "$*" in *" 10%%"*) [ -e "$T/once" ] || { touch "$T/once"; sleep 60; } ;; esac\necho "plymouth $*" >> "$LOG"\n' > "$BIN/plymouth"
  export APT_STATUS="$(for i in 10 20 30 40 50 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75; do echo "pmstatus:bash:$i.0:Unpacking"; done)"
  run "$S"
  [ "$(result)" = "ok" ]
  said | grep -q ' 7[0-9]%'
}

@test "apt failing with its progress on the screen is still a failed update" {
  export APT_RC=100 APT_STATUS='pmstatus:bash:42.8571:Unpacking bash (amd64)
pmerror:bash:42.8571:installed bash package post-installation script subprocess returned error exit status 1'
  run "$S"
  result | grep -q "^failed	Part of the update couldn't be installed"
  ! result | grep -qx ok || false
  said | grep -q ' 42%$'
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
