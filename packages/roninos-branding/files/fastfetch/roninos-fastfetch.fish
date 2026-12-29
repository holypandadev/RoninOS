# RoninOS: show fastfetch once when a terminal window opens (GNOME Terminal sets VTE_VERSION).
# The logo takes 40 columns and 19 lines. Text that does not fit beside it would wrap over it,
# so in a narrow window the logo goes on top, and in one also too short for that, it is left out.
if status is-interactive; and set -q VTE_VERSION; and not set -q RONINOS_FASTFETCH_SHOWN
    set -gx RONINOS_FASTFETCH_SHOWN 1
    if command -q fastfetch
        set -l text (fastfetch --pipe true --logo none 2>/dev/null)
        # --visible: the colours at the end are codes nobody sees. The two more are the gap after each name, a cursor move.
        set -l widest (string length --visible -- $text | sort -n | tail -n 1)
        if test -z "$widest"; or test (math $widest + 42) -le $COLUMNS
            fastfetch
        else if test (math (count $text) + 19) -le $LINES
            fastfetch --logo-position top
        else
            fastfetch --logo none
        end
    end
end
