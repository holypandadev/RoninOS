# Desktop hooks for RoninHub's Desktop and Settings sections

What RoninHub may write, and what the desktop does with it. All paths are per user unless said.

| Setting | RoninHub writes | Effect |
|---|---|---|
| Snap Assist off | `~/.config/roninos/snap-assist.off` (any content) | roninos-snap ignores drags, maximize-button hovers and Super+Z while it exists; read at every use. |
| Overview off | `~/.config/roninos/overview.off` | The Windows key opens the DMS app launcher instead; read at every press. |
| See-through windows, animations | `~/.config/hypr/roninos/user.lua` (Hyprland Lua, `hl.config{...}`) | Loaded last by hyprland.lua, so it wins; a file that fails to load is skipped and logged. Apply live with `hyprctl eval`. |
| Startup apps | `~/.config/autostart/<desktop-id>.desktop`, `Hidden=true` to switch one off | hyprland-session.target wants xdg-desktop-autostart.target. |
| Default terminal | `~/.config/xdg-terminals.list` (one desktop id per line) | Super+T and Super+Return run xdg-terminal-exec; the system default is `/etc/xdg/xdg-terminals.list` (GNOME Terminal). |
| Default apps | `xdg-mime default <desktop-id> <types>` | System defaults are in `/etc/xdg/mimeapps.list`. |
| Light/dark, bar style, palette | DMS settings through `dms ipc` | Switching the mode swaps the Katana wallpaper for its matching version; any other wallpaper stays. |
| Log in without a password | `/etc/greetd/config.toml` (as root, through RoninHub's helper): an `[initial_session]` table with `command = "/usr/bin/roninos-session"` and `user = "<name>"`; remove the table to turn it off | greetd starts that session once at boot without asking; `[default_session]` (the login screen) stays as it is. |
