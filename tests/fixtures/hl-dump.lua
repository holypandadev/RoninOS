-- Runs the RoninOS Hyprland config outside Hyprland and prints what Hyprland would get:
-- the merged hl.config values, the hyprbars buttons and the windows without a hyprbars bar.
-- Usage (from ~/.config/hypr): lua5.4 hl-dump.lua hyprland.lua
local cfg, buttons, nobar = {}, {}, {}
local function merge(dst, src) for k, v in pairs(src) do if type(v) == "table" and type(dst[k]) == "table" then merge(dst[k], v) else dst[k] = v end end end
local function proxy() return setmetatable({}, { __index = function() return proxy() end, __call = function() return proxy() end }) end
hl = setmetatable({
  config = function(t) merge(cfg, t) end,
  window_rule = function(r) if r["hyprbars:no_bar"] then nobar[#nobar + 1] = r.match.class end end,
  plugin = setmetatable({ load = function() end, hyprbars = { add_button = function(b) buttons[#buttons + 1] = b.icon end } }, { __index = function() return proxy() end }),
}, { __index = function() return proxy() end })
-- the plugin file is "there", as on the installed system
local real_open = io.open
io.open = function(p, ...) if p:match("libhyprbars%.so$") then return { close = function() end } end return real_open(p, ...) end
setmetatable(_G, { __index = function(_, k) error("undefined global '" .. tostring(k) .. "'", 2) end })
dofile(arg[1])
local g, d, b = cfg.general or {}, cfg.decoration or {}, (cfg.plugin or {}).hyprbars or {}
print("border_size=" .. tostring(g.border_size))
print("active_opacity=" .. tostring(d.active_opacity))
print("inactive_opacity=" .. tostring(d.inactive_opacity))
print("bar_text_align=" .. tostring(b.bar_text_align))
print("bar_color=" .. tostring(b.bar_color))
print("buttons=" .. table.concat(buttons, " "))
print("no_bar=" .. table.concat(nobar, " "))
