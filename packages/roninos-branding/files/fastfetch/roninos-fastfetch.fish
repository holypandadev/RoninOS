# RoninOS: show fastfetch once when a terminal window opens (GNOME Terminal sets VTE_VERSION).
if status is-interactive; and set -q VTE_VERSION; and not set -q RONINOS_FASTFETCH_SHOWN
    set -gx RONINOS_FASTFETCH_SHOWN 1
    command -q fastfetch; and fastfetch
end
