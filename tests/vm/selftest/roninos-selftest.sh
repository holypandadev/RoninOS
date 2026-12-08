#!/bin/bash
# RoninOS VM self-test (only in self-test ISOs).
#   prepare : as root before greetd: create user tester with an empty home, log it in through
#             greetd, and run "check" inside that session when Hyprland starts
#   check   : inside tester's session: Hyprland, monitors, the shell, an app; then idle numbers
# Results go to the serial console: RONINOS-IDLE: {json} and RONINOS-SELFTEST: PASS|FAIL <reason>.
set -u
out=/dev/ttyS0
say() { echo "$*" > "$out" 2>/dev/null || echo "$*"; }
cmdline_break() { sed -n 's/.*roninos\.selftest\.break=\([a-z]*\).*/\1/p' /proc/cmdline; }

prepare() {
  id tester >/dev/null 2>&1 || useradd -m -s /bin/bash -G video,audio,input,render tester
  cat > /etc/greetd/config.toml <<'TOML'
[terminal]
vt = 1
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
  touch "$XDG_RUNTIME_DIR/roninos-selftest.started"
  fail() { say "RONINOS-SELFTEST: FAIL $*"; exit 1; }
  for i in $(seq 1 120); do pgrep -x Hyprland >/dev/null && [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" -o -d "$XDG_RUNTIME_DIR/hypr" ] && break; sleep 1; done
  if [ -z "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
    HYPRLAND_INSTANCE_SIGNATURE=$(ls -t "$XDG_RUNTIME_DIR/hypr" 2>/dev/null | head -n1); export HYPRLAND_INSTANCE_SIGNATURE
  fi
  sleep 15
  pgrep -x Hyprland >/dev/null || fail hyprland "Hyprland is not running"
  [ "$(hyprctl monitors -j 2>/dev/null | jq length)" -ge 1 ] 2>/dev/null || fail hyprland "no monitors"
  [ -n "$(shell_pids)" ] || fail shell "the RoninDE shell is not running"
  hyprctl dispatch exec kitty >/dev/null
  ok=
  for i in $(seq 1 20); do hyprctl clients -j | jq -e '.[] | select(.class=="kitty")' >/dev/null && { ok=1; break; }; sleep 1; done
  [ -n "$ok" ] || fail app "kitty did not open"
  hyprctl dispatch closewindow class:kitty >/dev/null
  sleep 60
  used=$(awk '/MemTotal/{t=$2}/MemAvailable/{a=$2}END{print int((t-a)/1024)}' /proc/meminfo)
  shell=$(pss_mb shell); hypr=$(pss_mb hyprland)
  hz=$(getconf CLK_TCK); t0=$(( $(ticks hyprland) + $(ticks shell) )); sleep 60
  t1=$(( $(ticks hyprland) + $(ticks shell) ))
  cpu=$(awk -v d=$((t1 - t0)) -v hz="$hz" 'BEGIN{printf "%.2f", d / hz / 60 * 100}')
  renderer=$(hyprctl systeminfo 2>/dev/null | sed -n 's/.*GL_RENDERER: *//p; s/.*Renderer: *//p' | head -n1)
  [ -n "$renderer" ] || renderer=$(eglinfo -B 2>/dev/null | sed -n 's/.*OpenGL renderer string: //p' | head -n1)
  say "RONINOS-IDLE: $(jq -cn --argjson u "$used" --argjson s "$shell" --argjson h "$hypr" --argjson c "$cpu" --arg r "${renderer:-unknown}" '{used_mb:$u, shell_pss_mb:$s, hyprland_pss_mb:$h, cpu_pct_60s:$c, renderer:$r}')"
  say "RONINOS-SELFTEST: PASS"
}

case ${1:-} in prepare) prepare ;; check) check ;; *) echo "usage: $0 prepare|check" >&2; exit 64 ;; esac
