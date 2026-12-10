-- Runs a RoninOS Hyprland Lua file outside Hyprland: "hl" accepts any field and call, and any
-- other global that Lua itself does not define is an error, as it is inside Hyprland.
local function proxy() return setmetatable({}, { __index = function() return proxy() end, __call = function() return proxy() end }) end
hl = proxy()
setmetatable(_G, { __index = function(_, k) error("undefined global '" .. tostring(k) .. "'", 2) end })
dofile(arg[1])
