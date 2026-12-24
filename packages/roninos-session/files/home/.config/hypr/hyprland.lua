-- RoninOS Hyprland configuration (Lua), from Dux Modular Shell's template.
-- https://wiki.hypr.land/configuring/ . The shell (DMS) starts with the session through
-- dms.service when hyprland-session.target starts. Your own changes can go anywhere here;
-- RoninOS never overwrites this file once it is in your home.

require("roninos.env")

-- DMS_STARTUP_BEGIN
hl.on("hyprland.start", function()
	-- one after the other, and what the last session left is stopped first: after Hyprland ended
	-- abruptly, systemd had already started the shell again for the Hyprland that was gone, and the
	-- new session's bar showed one desktop and sent nothing to this one
	hl.exec_cmd("dbus-update-activation-environment --systemd --all" .. (os.getenv("HYPRLAND_NO_SD_TARGET") and ""
		or "; systemctl --user stop hyprland-session.target graphical-session.target dms.service; systemctl --user start hyprland-session.target"))
end)
-- DMS_STARTUP_END

-- X11 programs built on Chromium (Steam) read the cursor's theme only from the X resources, which
-- nothing filled: they drew the old arrow. A cursor picked in Settings (DMS keeps it in
-- ~/.Xresources) wins over RoninOS's.
hl.on("hyprland.start", function()
	hl.exec_cmd([[printf 'Xcursor.theme: %s\nXcursor.size: %s\n' "$XCURSOR_THEME" "$XCURSOR_SIZE" | xrdb -nocpp -merge; [ ! -f ~/.Xresources ] || xrdb -merge ~/.Xresources]])
end)

-- The PC's power button opens the power menu, which asks the open apps first; systemd turned the PC off at once.
-- roninos-power-key.service keeps systemd from it while this session runs, and only where this line is.
hl.bind("XF86PowerOff", hl.dsp.exec_cmd("timeout 3 dms ipc call powermenu open || { /usr/libexec/roninos/leave poweroff && systemctl poweroff; }"), { locked = true })

hl.config({
	input = {
		-- the keyboard chosen when installing, which roninos-session puts in XKB_DEFAULT_LAYOUT
		-- (an empty kb_layout does not inherit it: Hyprland then builds a US keymap)
		kb_layout = os.getenv("XKB_DEFAULT_LAYOUT") or "us",
		kb_variant = os.getenv("XKB_DEFAULT_VARIANT") or "",
		-- Alt+Shift beside a keyboard that cannot type Latin letters ("us,ru": roninos-keyboard-xkb)
		kb_options = os.getenv("XKB_DEFAULT_OPTIONS") or "",
		numlock_by_default = true,
		follow_mouse = 0,
		-- else the mouse still takes the keyboard to the window under it, between a tiled and a floating one
		float_switch_override_focus = 0,
		-- dms/input.lua is required later and wins per key
		touchpad = {
			tap_to_click = true,
			natural_scroll = true,
		},
	},
	general = {
		gaps_in = 5,
		gaps_out = 5,
		border_size = 0,  -- no coloured border; focus shows through opacity
		layout = "dwindle",
	},
	decoration = {
		rounding = 12,
		active_opacity = 1.0,
		inactive_opacity = 0.92,  -- windows without focus slightly see-through
		shadow = {
			enabled = true,
			range = 30,
			render_power = 4,
			offset = "0 5",
			color = "rgba(00000070)",
		},
	},
	-- no "Hyprland updated" or donation window after an update (owner 18 Dec)
	ecosystem = {
		no_update_news = true,
		no_donation_nag = true,
	},
	misc = {
		disable_hyprland_logo = true,
		disable_splash_rendering = true,
		background_color = "rgb(000000)",  -- black behind the desktop while it starts, not grey
	},
	-- focusing a window from the dock or the keyboard leaves the mouse where it is (owner 23 Dec: it
	-- jumped to the middle of the app)
	cursor = {
		no_warps = true,
	},
	-- a maximized window picked up by its title bar stays held by it: centred on the mouse, its bar
	-- went over the top of the screen, out of reach (owner 23 Dec: a double click that moved a bit)
	binds = {
		drag_center_window = false,
	},
	dwindle = {
		preserve_split = true,
	},
	master = {
		mfact = 0.5,
	},
})

hl.animation({ leaf = "windowsIn", enabled = true, speed = 3, bezier = "default" })
hl.animation({ leaf = "windowsOut", enabled = true, speed = 3, bezier = "default" })
hl.animation({ leaf = "workspaces", enabled = true, speed = 5, bezier = "default" })
hl.animation({ leaf = "windowsMove", enabled = true, speed = 4, bezier = "default" })
hl.animation({ leaf = "fade", enabled = true, speed = 3, bezier = "default" })
hl.animation({ leaf = "border", enabled = true, speed = 3, bezier = "default" })

hl.window_rule({ match = { class = "^(org\\.gnome\\.)" }, rounding = 12 })
hl.window_rule({ match = { class = "^(org\\.gnome\\.Calculator)$" }, float = true })
hl.window_rule({ match = { class = "^(gnome-calculator)$" }, float = true })
hl.window_rule({ match = { class = "^(galculator)$" }, float = true })
hl.window_rule({ match = { class = "^(blueman-manager)$" }, float = true })
hl.window_rule({ match = { class = "^(xdg-desktop-portal)$" }, float = true })
hl.window_rule({
	match = { class = "^(steam)$", title = "^(notificationtoasts)" },
	no_initial_focus = true,
	pin = true,
})
hl.window_rule({
	match = { class = "^(firefox)$", title = "^(Picture-in-Picture)$" },
	float = true,
})
hl.window_rule({ match = { class = "^(zoom)$" }, float = true })
hl.layer_rule({ match = { namespace = "^(quickshell)$" }, no_anim = true })
hl.layer_rule({ match = { namespace = "^dms:.*" }, no_anim = true })

require("dms.colors")
require("dms.outputs")
require("roninos.monitors")
require("dms.layout")
require("dms.cursor")
require("roninos.gpu")
require("dms.input")
require("dms.binds")
require("dms.binds-user")
require("dms.windowrules")
require("roninos.windows")
require("roninos.titlebars")
require("roninos.snap")
require("roninos.keys")

-- RoninHub's desktop switches (see-through windows, animations), loaded last so they win. A
-- broken file is skipped and logged; the rest of the config stays as it is.
local user_ok, user_err = pcall(require, "roninos.user")
if not user_ok and not tostring(user_err):find("module 'roninos.user' not found", 1, true) then
	print("roninos.user: " .. tostring(user_err))
end
