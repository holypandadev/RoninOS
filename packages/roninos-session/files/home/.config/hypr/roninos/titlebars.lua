-- RoninOS: a title bar on windows that do not draw their own, with minimize, maximize and close on the right,
-- from Hyprland's hyprbars plugin (package hyprland-plugin-hyprbars, rebuilt for this Hyprland).
-- hl.plugin.load registers the plugin; Hyprland loads it after this parse and parses the
-- config again, so the hyprbars table exists from the second parse on.
local hyprbars = "/usr/lib/x86_64-linux-gnu/hyprland/plugins/libhyprbars.so"
local f = io.open(hyprbars)
if not f then return end
f:close()
hl.plugin.load(hyprbars)

if not (hl.plugin and hl.plugin.hyprbars) then return end

-- Looks like KDE's Breeze Dark title bar: centred title, minimize, maximize and close icons on
-- the right. Colours from Breeze Dark's window manager colours (active title bar 39,44,49).
hl.config({
    plugin = {
        hyprbars = {
            bar_height = 30,
            bar_color = "rgb(272c31)",
            ["col.text"] = "rgb(fcfcfc)",
            bar_text_size = 10,
            -- the icons are Material Symbols glyphs (the font DMS ships); text falls back to DejaVu Sans
            bar_text_font = "DejaVu Sans, Material Symbols Rounded",
            bar_text_align = "center",
            bar_padding = 10,
            bar_button_padding = 4,
            bar_buttons_alignment = "right",
            -- inside the window's box: a maximized window's bar cannot slip under the top panel
            bar_part_of_window = true,
            on_double_click = [[hyprctl dispatch 'hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" })']],
        },
    },
})

-- Added right to left: close is the rightmost, as in KDE. Breeze-like plain icons on the bar's
-- colour: Material Symbols close (U+E5CD), expand_less (U+E5CE) and expand_more (U+E5CF).
hl.plugin.hyprbars.add_button({
    bg_color = "rgb(272c31)", fg_color = "rgb(fcfcfc)", size = 28, icon = "\u{e5cd}",
    action = "hyprctl dispatch 'hl.dsp.window.close()'",
})
hl.plugin.hyprbars.add_button({
    bg_color = "rgb(272c31)", fg_color = "rgb(fcfcfc)", size = 28, icon = "\u{e5ce}",
    action = [[hyprctl dispatch 'hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" })']],
})
-- Minimize: the window goes to the hidden workspace (see windows.lua); its dock icon brings it back.
hl.plugin.hyprbars.add_button({
    bg_color = "rgb(272c31)", fg_color = "rgb(fcfcfc)", size = 28, icon = "\u{e5cf}",
    action = [[hyprctl dispatch 'hl.dsp.window.move({ workspace = "special:minimized", follow = false })']],
})

-- Apps that draw their own title bar (client-side decorations) get no second bar on top.
-- Before 2026-12-10 every window had one, so Discord, the browser and GNOME apps showed two.
for _, class in ipairs({
    "^(discord|vesktop|Slack|spotify|obsidian|code|Code|code-oss|VSCodium)$",  -- Electron apps
    "^(chromium|Chromium|google-chrome|brave-browser|firefox|org\\.mozilla\\.firefox)$",
    "^(org\\.gnome\\..*|gnome-.*|nautilus|org\\.gnome\\.Nautilus|org\\.gnome\\.Terminal)$",  -- GTK/libadwaita
    "^(com\\.github\\..*|io\\.github\\..*|com\\.discordapp\\.Discord|com\\.spotify\\.Client)$",
    "^(org\\.quickshell|dms|dev\\.duxlabs\\.shell.*)$",  -- DMS windows (Settings, System Monitor) draw their own header
    "^(zenity)$",  -- zenity's dialogs (winetricks)
    "^(org\\.roninos\\.Hub)$",  -- RoninHub draws its own, like Discord
    -- Steam draws its own header, which now moves it (RoninOS's Hyprland answers X11 move requests;
    -- it showed two bars, owner 19 Dec); games (steam_app_<id>, Proton through umu from Lutris or
    -- Heroic as steam_app_default or steam_app_umu-<id>, gamescope) fill their own window
    "^(steam|com\\.valvesoftware\\.Steam|steam_app_.+|gamescope)$",
}) do
    hl.window_rule({ match = { class = class }, ["hyprbars:no_bar"] = true })
end
-- and any window that says it is a game (Wayland content type, as SDL sets it): audit 20 Dec
hl.window_rule({ match = { content = "game" }, ["hyprbars:no_bar"] = true })
-- Not Zed: it asks Hyprland to draw its bar, so without one it had no way to close, minimize or
-- maximize (owner 18 Dec).
