-- RoninOS: the login screen's Hyprland (dms-greeter -C, from /etc/greetd/config.toml; dms-greeter adds
-- its own start-up after this file). It types on the system's keyboard, the one chosen when installing
-- (/etc/default/keyboard): Hyprland ignores XKB_DEFAULT_LAYOUT and would otherwise build a US keymap.
local layout, variant = "us", ""
local f = io.open(os.getenv("RONINOS_KEYBOARD_FILE") or "/etc/default/keyboard", "r")
if f then
	for line in f:lines() do
		local k, v = line:match('^%s*(XKB%u+)%s*=%s*"?([^"]*)"?%s*$')
		if k == "XKBLAYOUT" and v ~= "" then layout = v end
		if k == "XKBVARIANT" then variant = v end
	end
	f:close()
end
-- what dms-greeter's own config sets, which this file replaces
hl.env("DMS_RUN_GREETER", "1")
hl.config({
	misc = { disable_hyprland_logo = true },
	input = { kb_layout = layout, kb_variant = variant },
})
