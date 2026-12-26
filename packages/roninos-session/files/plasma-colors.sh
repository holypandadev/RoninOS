# Plasma writes its look over the one GTK apps have: RoninOS's is kept first (see the program).
[ ! -x /usr/libexec/roninos/look ] || timeout 10 /usr/libexec/roninos/look plasma >/dev/null 2>&1 || :
# Plasma reads this as it starts, before its colours: the scheme chosen in it, which RoninOS's own session set aside
# (see the program), is put back.
[ ! -x /usr/libexec/roninos/kde-colors ] || /usr/libexec/roninos/kde-colors plasma >/dev/null 2>&1 || :
