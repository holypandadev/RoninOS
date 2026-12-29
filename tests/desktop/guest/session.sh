#!/bin/bash
# session.sh: what the tests do as root in the VM with the desktop's session and the login screen
greetd=/etc/greetd/config.toml pam=/etc/pam.d/greetd home=/home/tester
as_user() { runuser -u tester -- env HOME=$home XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus "$@"; }
current() {
  local s
  for s in $(loginctl list-sessions --no-legend | awk '$2 == 1000 { print $1 }'); do
    [ "$(loginctl show-session "$s" -P Class)" = user ] && [ -n "$(loginctl show-session "$s" -P Seat)" ] && echo "$s"
  done | tail -n 1
}
# the session ends; the user's own service manager lives on for some seconds, as when a person leaves
end_session() { local s; s=$(current); [ -z "$s" ] || loginctl terminate-session "$s"; }
own_login() { cp /var/tmp/greetd.toml $greetd; cp /var/tmp/greetd.pam $pam; }
case ${1:-} in
save) cp -n $greetd /var/tmp/greetd.toml; cp -n $pam /var/tmp/greetd.pam; [ -s /var/tmp/greetd.toml ] && [ -s /var/tmp/greetd.pam ] && echo saved ;;
enter)  # enter SECONDS COMMAND [DESKTOP]: ends the session and starts COMMAND as the next one, that long after
  own_login
  # the login screen says "wayland" when it opens a session; this shortcut has to say it, or GNOME closes
  [ -z "${4:-}" ] || sed -i "/common-session/i session optional pam_systemd.so class=user type=wayland desktop=$4" $pam
  printf '\n[initial_session]\ncommand = "%s"\nuser = "tester"\n' "$3" >> $greetd
  end_session; sleep "$2"; echo "the user's manager was $(systemctl is-active user@1000)"
  rm -f /run/greetd*.run; systemctl reset-failed greetd; systemctl restart greetd ;;
back) own_login; end_session; sleep 12; systemctl reset-failed greetd; systemctl restart greetd; echo back ;;
no-shortcut)  # the login screen's own files again, on the disk: a power cut comes next
  own_login; sync $greetd $pam /etc/greetd /etc/pam.d; echo "shortcuts=$(grep -c initial_session $greetd)" ;;
login-screen)  # Debian's question "which login screen", answered as a person does
  printf '#!/bin/sh\nsed -i "s/^\\(shared.default-x-display-manager=\\).*/\\1\\"%s\\"/" "$1"\n' "$2" > /var/tmp/answer; chmod +x /var/tmp/answer
  EDITOR=/var/tmp/answer VISUAL=/var/tmp/answer DEBIAN_FRONTEND=editor dpkg-reconfigure -f editor greetd > /var/tmp/login-screen.log 2>&1
  echo "rc=$? $(cat /etc/X11/default-display-manager) $(readlink /etc/systemd/system/display-manager.service)" ;;
owner) f=$home/.local/state/roninos/look/owner; if [ -e $f ]; then echo "owner=$(tr ' ' + < $f)"; else echo owner=nobody; fi ;;
look-by-hand)
  for d in gnome roninos; do
    s=$(date +%s%N); as_user /usr/libexec/roninos/look $d > /dev/null 2>&1; echo "$d rc=$? $((($(date +%s%N) - s) / 1000000)) ms"
  done ;;
kde-colour)  # the colour of a window's background in KDE apps
  c=$(sed -n '/^\[Colors:Window\]/,/^\[/p' $home/.config/kdeglobals 2>/dev/null | sed -n 's/^BackgroundNormal=//p' | head -n 1); echo "window=${c:-none}" ;;
new-account)  # the account as on its first day
  loginctl terminate-user tester; sleep 8; systemctl stop user@1000; rm -rf /home/tester.old
  mv $home /home/tester.old && cp -a /etc/skel $home && chown -R tester:tester $home && echo new ;;
forget-shell)  # the shell stopped, its files newer than any compiled code, and that code deleted
  loginctl terminate-user tester
  for _ in $(seq 20); do pgrep -u 1000 -f quickshell > /dev/null || break; sleep 0.5; done
  qml=/usr/share/quickshell/dms cache=$home/.cache/quickshell
  echo "alive=$(pgrep -u 1000 -fc quickshell)"; find $qml -name '*.qml' -exec touch {} +
  echo "files=$(find $qml -name '*.qml' | wc -l) touched=$(find $qml -name '*.qml' -mmin -5 | wc -l) before=$(find $cache -name qmlcache.pack 2>/dev/null | wc -l)"
  [ ! -d $cache ] || find $cache -name qmlcache.pack -delete
  echo "after=$(find $cache -name qmlcache.pack 2>/dev/null | wc -l)" ;;
*) echo "session.sh: what is \"${1:-}\"?"; exit 2 ;;
esac
