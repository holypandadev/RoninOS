# Plasma writes its look over the one GTK apps have: RoninOS's is kept first (see the program).
[ ! -x /usr/libexec/roninos/look ] || timeout 10 /usr/libexec/roninos/look plasma >/dev/null 2>&1 || :
# Plasma reads this as it starts, before its colours: the scheme chosen in it, which RoninOS's own session set aside
# (see the program), is put back.
[ ! -x /usr/libexec/roninos/kde-colors ] || /usr/libexec/roninos/kde-colors plasma >/dev/null 2>&1 || :
# The RoninOS session before it may still be ending: its last step (roninos-session-end) stops the desktop's targets,
# and that late it took Plasma's KWin down, back to the login screen. Plasma waits for it, 5 s at most, and stops what
# is left of it. Not when it is a session in use on another console: its last step is still there, or its Hyprland
# answers. And not without anything of RoninOS's: a GNOME on another console has the same graphical-session.target.
i=0; while [ $i -lt 50 ] && systemctl --user --quiet is-active roninos-session-end.service; do sleep 0.1; i=$((i + 1)); done
if [ $i -lt 50 ] && ! env -u HYPRLAND_INSTANCE_SIGNATURE /usr/libexec/roninos/hyprland-session alive && {
  systemctl --user --quiet is-active hyprland-session.target ||
  systemctl --user --no-legend list-jobs graphical-session.target | grep -q ' stop '
}; then timeout 10 /usr/libexec/roninos/hyprland-session clear || :; fi
