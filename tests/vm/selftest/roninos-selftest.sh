#!/bin/bash
# RoninOS VM self-test (only in self-test ISOs).
#   prepare : as root before greetd: create user tester with an empty home, log it in through
#             greetd, and run "check" inside that session when Hyprland starts
#   check   : inside tester's session: Hyprland, monitors, the shell, an app; then idle numbers
#   watchdog: as root, 5 minutes after prepare: a failure if no session ever started the check
#   measure : as root, when check asks: memory and CPU of Hyprland and the shell. Hyprland has
#             cap_sys_nice, which makes its /proc files unreadable by the session's own user.
# Results go to the serial console: RONINOS-IDLE: {json} and RONINOS-SELFTEST: PASS|FAIL <reason>.
set -u
out=/dev/ttyS0
say() { echo "$*" > "$out" 2>/dev/null || echo "$*"; }
cmdline_break() { sed -n 's/.*roninos\.selftest\.break=\([a-z]*\).*/\1/p' /proc/cmdline; }

prepare() {
  id tester >/dev/null 2>&1 || useradd -m -s /bin/bash -G video,audio,input,render,systemd-journal tester
  cat > /etc/greetd/config.toml <<'TOML'
[terminal]
vt = 7
[default_session]
command = "/usr/bin/roninde-session"
user = "tester"
[initial_session]
command = "/usr/bin/roninde-session"
user = "tester"
TOML
  chmod a+rw /dev/ttyS0 2>/dev/null || true
  # The check runs as a user service when tester's session starts; it waits for Hyprland.
  install -d -o tester -g tester /home/tester/.config/systemd/user/default.target.wants
  cat > /home/tester/.config/systemd/user/roninos-selftest.service <<'UNIT'
[Unit]
Description=RoninOS self-test checks
[Service]
Type=oneshot
ExecStart=/usr/lib/roninos-selftest/roninos-selftest.sh check
[Install]
WantedBy=default.target
UNIT
  ln -sf ../roninos-selftest.service /home/tester/.config/systemd/user/default.target.wants/roninos-selftest.service
  chown -R tester:tester /home/tester/.config
  # The idle numbers are measured as root when the check touches /run/roninos-selftest/measure.
  install -d -m 1777 /run/roninos-selftest
  cat > /run/systemd/system/roninos-selftest-measure.path <<'UNIT'
[Path]
PathExists=/run/roninos-selftest/measure
UNIT
  cat > /run/systemd/system/roninos-selftest-measure.service <<'UNIT'
[Service]
Type=oneshot
ExecStart=/usr/lib/roninos-selftest/roninos-selftest.sh measure
UNIT
  systemctl daemon-reload && systemctl start roninos-selftest-measure.path || true
  # Without a graphical session the check never runs; say so instead of staying silent.
  systemd-run --quiet --on-active=300 --unit=roninos-selftest-watchdog /usr/lib/roninos-selftest/roninos-selftest.sh watchdog || true
  # Deliberate breakage, to prove the check notices (boot-test.sh --break=...).
  case $(cmdline_break) in
    shell) for q in /usr/bin/qs /usr/bin/quickshell; do [ -e "$q" ] && chmod a-x "$q"; done ;;
    hyprland) sed -i 's|^command = .*|command = "/usr/bin/sleep infinity"|' /etc/greetd/config.toml ;;
  esac
}

# The shell's own process: qs/quickshell, not the "qs ... ipc call" helpers the session also runs.
shell_pids() {
  local p
  for p in $(pgrep -x qs; pgrep -x quickshell); do
    tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null | grep -qw ipc || echo "$p"
  done
}
pids() { if [ "$1" = shell ]; then shell_pids; else pgrep -x Hyprland; fi; }
pss_mb() { # sum of PSS (MB) of shell|hyprland processes
  local t=0 p v
  for p in $(pids "$1"); do
    v=$(awk '/^Pss:/{print $2}' /proc/$p/smaps_rollup 2>/dev/null); t=$((t + ${v:-0}))
  done
  echo $((t / 1024))
}
ticks() { local t=0 p; for p in $(pids "$1"); do t=$((t + $(awk '{print $14+$15}' /proc/$p/stat 2>/dev/null || echo 0))); done; echo $t; }

check() {
  # one run per boot
  [ -e "$XDG_RUNTIME_DIR/roninos-selftest.started" ] && exit 0
  touch "$XDG_RUNTIME_DIR/roninos-selftest.started" /tmp/roninos-selftest.started
  fail() { say "RONINOS-SELFTEST: FAIL $*"; exit 1; }
  for i in $(seq 1 120); do pgrep -x Hyprland >/dev/null && [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" -o -d "$XDG_RUNTIME_DIR/hypr" ] && break; sleep 1; done
  if [ -z "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
    HYPRLAND_INSTANCE_SIGNATURE=$(ls -t "$XDG_RUNTIME_DIR/hypr" 2>/dev/null | head -n1); export HYPRLAND_INSTANCE_SIGNATURE
  fi
  sleep 15
  pgrep -x Hyprland >/dev/null || fail hyprland "Hyprland is not running"
  mon=$(hyprctl monitors -j 2>&1 || true)
  [ "$(jq length <<<"$mon" 2>/dev/null || echo 0)" -ge 1 ] 2>/dev/null \
    || fail hyprland "no monitors (sig=${HYPRLAND_INSTANCE_SIGNATURE:-none}; hyprctl: $(printf '%s' "$mon" | tr '\n' ' ' | cut -c1-200))"
  [ -n "$(shell_pids)" ] || fail shell "the RoninDE shell is not running"
  # A running process is not enough: the shell must have put its layers (bar, background) on screen.
  for i in $(seq 1 60); do
    hyprctl layers -j 2>/dev/null | jq -e '[.. | .namespace? // empty | select(startswith("quickshell:"))] | length > 0' >/dev/null && break
    sleep 1
  done
  hyprctl layers -j 2>/dev/null | jq -e '[.. | .namespace? // empty | select(startswith("quickshell:"))] | length > 0' >/dev/null \
    || fail shell "the RoninDE shell shows nothing ($(ls -t "$XDG_RUNTIME_DIR"/quickshell/by-id/*/log.log 2>/dev/null | head -n1 | xargs -r grep ERROR | tail -n 1 | cut -c1-300))"
  # roninos-tuning is live, not just installed.
  [ "$(cat /proc/sys/vm/max_map_count)" = 2147483642 ] || fail tuning "vm.max_map_count is $(cat /proc/sys/vm/max_map_count)"
  [ "$(cat /proc/sys/net/ipv4/tcp_congestion_control)" = bbr ] || fail tuning "TCP congestion control is $(cat /proc/sys/net/ipv4/tcp_congestion_control)"
  grep -q '^/dev/zram0 ' /proc/swaps || fail tuning "no zram swap ($(tr '\n' ' ' < /proc/swaps))"
  [ -e /dev/ntsync ] || fail tuning "the ntsync module is not loaded"
  # boot-test.sh attaches a blank SSD and a blank hard disk (sd*; the live ISO itself is sr0).
  ssd=0 hdd=0
  # Evidence for scheduler failures: every disk's state, and udev's and the kernel's lines about it.
  iodiag() {
    local n=${1##*/}
    say "RONINOS-IODIAG: now $n rot=$(cat "$1/queue/rotational") $(cat "$1/queue/scheduler") nr_hw=$(ls "$1/mq" 2>/dev/null | wc -l) bfq=$(grep -c '^bfq ' /proc/modules)"
    sleep 10
    say "RONINOS-IODIAG: +10s $n $(cat "$1/queue/scheduler")"
    journalctl -b -o short-monotonic --no-pager 2>&1 | grep -iE "$n|scheduler|elevator|bfq|60-roninos|modules-load" | tail -n 25 | while IFS= read -r l; do say "RONINOS-IODIAG: ${l:0:300}"; done
  }
  for d in /sys/block/sd*; do say "RONINOS-IOSCHED: ${d##*/} rot=$(cat "$d/queue/rotational") $(cat "$d/queue/scheduler")"; done
  for d in /sys/block/sd*; do
    [ -e "$d/queue/scheduler" ] || continue
    if [ "$(cat "$d/queue/rotational")" = 0 ]; then
      grep -q '\[mq-deadline\]' "$d/queue/scheduler" || { iodiag "$d"; fail tuning "SSD ${d##*/}: $(cat "$d/queue/scheduler")"; }; ssd=1
    else
      grep -q '\[bfq\]' "$d/queue/scheduler" || { iodiag "$d"; fail tuning "HDD ${d##*/}: $(cat "$d/queue/scheduler")"; }; hdd=1
    fi
  done
  [ $ssd = 1 ] && [ $hdd = 1 ] || fail tuning "the test disks were not seen (ssd=$ssd hdd=$hdd)"
  # Hyprland 0.57 with a Lua config: dispatch takes Lua.
  hyprctl dispatch 'hl.dsp.exec_cmd("kitty")' >/dev/null
  ok=
  for i in $(seq 1 20); do hyprctl clients -j | jq -e '.[] | select(.class=="kitty")' >/dev/null && { ok=1; break; }; sleep 1; done
  [ -n "$ok" ] || fail app "kitty did not open"
  # The terminal runs fish (autocompletion), and fish shows fastfetch once when the window opens.
  # kitty starts helpers (kitten) too: look for a fish whose ancestors include kitty.
  under_kitty() { local a=$1; while [ "${a:-1}" -gt 1 ]; do [ "$(cat /proc/$a/comm 2>/dev/null)" = kitty ] && return 0; a=$(awk '{print $4}' /proc/$a/stat 2>/dev/null); done; return 1; }
  fishok=
  for i in $(seq 1 15); do
    for p in $(pgrep -x fish); do under_kitty "$p" && { fishok=1; break; }; done
    [ -n "$fishok" ] && break; sleep 1
  done
  if [ -z "$fishok" ]; then
    say "RONINOS-SHELLDIAG: $(ps -eo pid,ppid,comm --no-headers | awk '$3 ~ /kitt|fish|bash|sh$/' | tr -s ' ' | tr '\n' '|' | cut -c1-300)"
    say "RONINOS-SHELLDIAG: conf: $(grep -h '^shell' ~/.config/kitty/kitty.conf 2>&1 | head -n2 | tr '\n' '|')"
    fail shell "kitty does not run fish"
  fi
  command -v fastfetch >/dev/null || fail fastfetch "fastfetch is not installed"
  ff=$(fastfetch --pipe --logo none 2>/dev/null | sed 's/\x1b\[[0-9;]*[A-Za-z]//g')
  grep -q '^OS  *RoninOS' <<<"$ff" || fail fastfetch "fastfetch does not name RoninOS"
  ! grep -qi 'debian\|+deb[0-9]' <<<"$ff" || fail fastfetch "fastfetch shows Debian: $(grep -i 'debian\|+deb[0-9]' <<<"$ff" | head -n1)"
  say "RONINOS-FASTFETCH: $(grep -E '^(OS|Kernel|CPU|GPU|Memory|Shell|Desktop|Compositor) ' <<<"$ff" | tr -s ' ' | tr '\n' '|' | cut -c1-400)"
  sleep 3
  pkill -x kitty
  touch /run/roninos-selftest/measure
  for i in $(seq 1 200); do [ -s /run/roninos-selftest/idle.json ] && break; sleep 1; done
  [ -s /run/roninos-selftest/idle.json ] || fail measure "the root measurement wrote nothing"
  # Hyprland logs "Vendor: <GL vendor>" and then "Renderer: <GL renderer>" when its OpenGL
  # renderer starts. Other lines carry "Renderer: " too (EGL notes), so take the one after Vendor.
  hlog="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/hyprland.log"
  renderer=$(awk '/Vendor: /{v=1; next} v && /Renderer: /{sub(/.*Renderer: */, ""); print; exit}' "$hlog" 2>/dev/null)
  say "RONINOS-GLLOG: $(grep -m4 -E 'Vendor: |Renderer: ' "$hlog" 2>/dev/null | tr '\n' '|' | cut -c1-400)"
  say "RONINOS-IDLE: $(jq -c --arg r "${renderer:-unknown}" '. + {renderer:$r}' /run/roninos-selftest/idle.json)"
  say "RONINOS-SELFTEST: PASS"
}

measure() {
  sleep 60
  local used shell hypr hz t0 t1 cpu
  used=$(awk '/MemTotal/{t=$2}/MemAvailable/{a=$2}END{print int((t-a)/1024)}' /proc/meminfo)
  shell=$(pss_mb shell); hypr=$(pss_mb hyprland)
  hz=$(getconf CLK_TCK); t0=$(( $(ticks hyprland) + $(ticks shell) )); sleep 60
  t1=$(( $(ticks hyprland) + $(ticks shell) ))
  cpu=$(awk -v d=$((t1 - t0)) -v hz="$hz" 'BEGIN{printf "%.2f", d / hz / 60 * 100}')
  jq -cn --argjson u "$used" --argjson s "$shell" --argjson h "$hypr" --argjson c "$cpu" \
    '{used_mb:$u, shell_pss_mb:$s, hyprland_pss_mb:$h, cpu_pct_60s:$c}' > /run/roninos-selftest/idle.tmp
  mv /run/roninos-selftest/idle.tmp /run/roninos-selftest/idle.json
}

watchdog() {
  [ -e /tmp/roninos-selftest.started ] || say "RONINOS-SELFTEST: FAIL hyprland no graphical session started the check within 300 s"
}

case ${1:-} in prepare) prepare ;; check) check ;; watchdog) watchdog ;; measure) measure ;; *) echo "usage: $0 prepare|check|watchdog|measure" >&2; exit 64 ;; esac
