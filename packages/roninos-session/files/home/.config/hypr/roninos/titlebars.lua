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

-- Looks like KDE's Breeze title bar: centred title, minimize, maximize and close icons on the right, in the
-- colours Breeze gives an active window: the light ones in light mode, the dark ones in dark mode. The shell
-- notes the mode in its session file and then writes dms/colors.lua, which makes Hyprland read this again.
local bar, text = "rgb(272c31)", "rgb(fcfcfc)"
local state = os.getenv("XDG_STATE_HOME")
if not state or state == "" then state = (os.getenv("HOME") or "") .. "/.local/state" end
local session = io.open(state .. "/dms/session.json")
if session then
    if (session:read("a") or ""):find('"isLightMode"%s*:%s*true') then bar, text = "rgb(e3e5e7)", "rgb(232629)" end
    session:close()
end

hl.config({
    plugin = {
        hyprbars = {
            bar_height = 30,
            bar_color = bar,
            ["col.text"] = text,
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

-- Added right to left: close is the rightmost, as in KDE. Breeze-like plain icons with nothing behind them
-- (the bar's colour showed as a circle on a window without focus, which is see-through): Material Symbols close (U+E5CD), expand_less (U+E5CE) and expand_more (U+E5CF).
local none = "rgba(00000000)"
hl.plugin.hyprbars.add_button({
    bg_color = none, fg_color = text, size = 28, icon = "\u{e5cd}",
    action = "hyprctl dispatch 'hl.dsp.window.close()'",
})
hl.plugin.hyprbars.add_button({
    bg_color = none, fg_color = text, size = 28, icon = "\u{e5ce}",
    action = [[hyprctl dispatch 'hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" })']],
})
-- Minimize: the window goes to the hidden workspace (see windows.lua); its dock icon brings it back.
hl.plugin.hyprbars.add_button({
    bg_color = none, fg_color = text, size = 28, icon = "\u{e5cf}",
    action = [[hyprctl dispatch 'hl.dsp.window.move({ workspace = "special:minimized", follow = false })']],
})

-- hyprbars asks each window: one that draws its own title bar gets no second one, and one that leaves
-- it to the system gets this (RoninOS's Hyprland and hyprbars; before, every app was listed here by
-- name, so one not listed showed two bars, and one listed whose own setting hands the bar to the system,
-- as Firefox's and VS Code's do, had none and no buttons: 23 Dec). Here, only the windows that want no
-- bar and do not say so.
for _, class in ipairs({
    "^(org\\.quickshell|dms|dev\\.duxlabs\\.shell.*)$",  -- DMS windows (Settings, System Monitor) draw their own header
    "^(zenity)$",  -- zenity's dialogs (winetricks)
    "^(roninos-dialog)$",  -- Hyprland's questions (app not responding): it lets nobody close them, so the X did nothing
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
