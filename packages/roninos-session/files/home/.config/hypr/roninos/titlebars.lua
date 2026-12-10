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
            bar_text_font = "DejaVu Sans",
            bar_text_align = "center",
            bar_padding = 10,
            bar_button_padding = 6,
            bar_buttons_alignment = "right",
            on_double_click = [[hyprctl dispatch 'hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" })']],
        },
    },
})

-- Added right to left: close is the rightmost, as in KDE. Plain icons on the bar's colour, like
-- Breeze's (DejaVu Sans has the three glyphs).
hl.plugin.hyprbars.add_button({
    bg_color = "rgb(272c31)", fg_color = "rgb(fcfcfc)", size = 18, icon = "✕",
    action = "hyprctl dispatch 'hl.dsp.window.close()'",
})
hl.plugin.hyprbars.add_button({
    bg_color = "rgb(272c31)", fg_color = "rgb(fcfcfc)", size = 18, icon = "⌃",
    action = [[hyprctl dispatch 'hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" })']],
})
-- Minimize: the window goes to a hidden workspace; its dock icon brings it back.
hl.plugin.hyprbars.add_button({
    bg_color = "rgb(272c31)", fg_color = "rgb(fcfcfc)", size = 18, icon = "⌄",
    action = [[hyprctl dispatch 'hl.dsp.window.move({ workspace = "special:minimized", silent = true })']],
})

-- Apps that draw their own title bar (client-side decorations) get no second bar on top.
-- Before 2026-12-10 every window had one, so Discord, the browser and GNOME apps showed two.
for _, class in ipairs({
    "^(discord|vesktop|Slack|spotify|obsidian|code|Code|code-oss|VSCodium)$",  -- Electron apps
    "^(helium|Helium|chromium|Chromium|google-chrome|brave-browser|firefox|org\\.mozilla\\.firefox)$",
    "^(org\\.gnome\\..*|gnome-.*|nautilus|org\\.gnome\\.Nautilus|org\\.gnome\\.Terminal)$",  -- GTK/libadwaita
    "^(com\\.github\\..*|io\\.github\\..*|com\\.discordapp\\.Discord|com\\.spotify\\.Client|com\\.valvesoftware\\.Steam|steam)$",
    "^(org\\.quickshell|dms)$",  -- DMS windows (Settings) draw their own header
}) do
    hl.window_rule({ match = { class = class }, ["hyprbars:no_bar"] = true })
end
