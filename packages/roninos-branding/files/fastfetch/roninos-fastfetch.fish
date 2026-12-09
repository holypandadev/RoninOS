# RoninOS: show fastfetch (logo, system and PC info) when a terminal window opens.
# Once per window: shells started inside it do not repeat it.
if status is-interactive; and set -q KITTY_WINDOW_ID; and not set -q RONINOS_FASTFETCH_SHOWN
    set -gx RONINOS_FASTFETCH_SHOWN 1
    command -q fastfetch; and fastfetch
end
