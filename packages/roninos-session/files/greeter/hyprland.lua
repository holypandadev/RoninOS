-- RoninOS: the login screen's Hyprland (dms-greeter -C, from /etc/greetd/config.toml; dms-greeter adds
-- its own start-up after this file). It types on the system's keyboard, the one chosen when installing
-- (/etc/default/keyboard): Hyprland ignores XKB_DEFAULT_LAYOUT and would otherwise build a US keymap.
local layout, variant, options = "us", "", ""
local f = io.open(os.getenv("RONINOS_KEYBOARD_FILE") or "/etc/default/keyboard", "r")
if f then
	for line in f:lines() do
		local k, v = line:match('^%s*(XKB%u+)%s*=%s*"?([^"]*)"?%s*$')
		if k == "XKBLAYOUT" and v ~= "" then layout = v end
		if k == "XKBVARIANT" then variant = v end
		if k == "XKBOPTIONS" then options = v end
	end
	f:close()
end
-- It speaks the language chosen when installing: greetd's PAM does not read /etc/default/locale, so
-- the greeter got no LANG and showed English on a Spanish install (VM 18 Dec).
local lf = io.open(os.getenv("RONINOS_LOCALE_FILE") or "/etc/default/locale", "r")
if lf then
	for line in lf:lines() do
		local v = line:match('^%s*LANG%s*=%s*"?([^"]*)"?%s*$')
		if v and v ~= "" then hl.env("LANG", v) end
	end
	lf:close()
end
-- what dms-greeter's own config sets, which this file replaces
hl.env("DMS_RUN_GREETER", "1")
hl.config({
	-- black until the login screen draws, as in the session: it was grey for a moment, with one of
	-- Hyprland's phrases at the bottom (captures of 23 Dec)
	misc = { disable_hyprland_logo = true, disable_splash_rendering = true, background_color = "rgb(000000)" },
	-- no "Hyprland updated" or donation window over the login screen (owner 18 Dec)
	ecosystem = { no_update_news = true, no_donation_nag = true },
	-- NumLock on, as in the session: a password with digits typed on the number pad (audit 18 Dec)
	input = { kb_layout = layout, kb_variant = variant, kb_options = options, numlock_by_default = true },
})
-- The screens as in the session (owner 18 Dec): each at its own resolution and best refresh rate, at a
-- scale for its size, and the focus on the best one (no account here, so no main screen chosen).
local ok, M = pcall(dofile, "/usr/share/roninos/session/home/.config/hypr/roninos/monitors.lua")
-- The password box goes to the main screen chosen in Settings > Displays (greeter-start writes it to
-- this account's ~/.config/roninos/primary-screen). dms-greeter draws it on the first screen Qt
-- lists, the first output Hyprland announced, and reads no setting for it (audit 20 Dec: the box
-- stayed on the first connector). So the other screens are off until Hyprland has started and on
-- again then: their outputs come after the main one's. Only once the main screen is there: one not
-- plugged in turns nothing off. hl.monitor merges into the rule an output has, so they are turned on
-- again by name, then set up as in the session (review 20 Dec: they stayed off).
if ok and type(M) == "table" and M.primary then
	local started, main_there, waiting, held = false, false, {}, {}
	local function hold(m)
		held[#held + 1] = m
		hl.monitor({ output = m.name, disabled = true })
	end
	hl.on("monitor.added", function(m)
		if started or not (m and m.name) then return end
		if m.name == M.primary then
			main_there = true
			for _, w in ipairs(waiting) do hold(w) end
			waiting = {}
		elseif main_there then
			hold(m)
		else
			waiting[#waiting + 1] = m
		end
	end)
	hl.on("hyprland.start", function()
		started = true
		for _, m in ipairs(held) do
			hl.monitor({ output = m.name, disabled = false })
			M.apply(m)
		end
		held, waiting = {}, {}
	end)
end
