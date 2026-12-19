-- RoninOS: every screen at its highest resolution and, at that, its highest refresh rate ("highres";
-- Hyprland's "preferred" is often 60 Hz on a 144 Hz monitor), at a scale from its pixel density
-- (Hyprland's own guess is 1.5 from 140 pixels per inch: a 15.6" 1080p screen, 141, came up with
-- everything far too big). Owner's PC, 18 Dec. A screen set in Settings > Displays (DMS writes
-- dms/outputs.lua) keeps what was set there.
local M = {}

function M.scale(m)
    local w, h = tonumber(m.physical_width) or 0, tonumber(m.physical_height) or 0
    local pw, ph = tonumber(m.width) or 0, tonumber(m.height) or 0
    if w <= 0 or h <= 0 or pw <= 0 or ph <= 0 then return 1 end  -- no size given (TVs, projectors)
    local ppi = math.sqrt(pw * pw + ph * ph) / (math.sqrt(w * w + h * h) / 25.4)
    if ppi >= 220 then return 2 end
    if ppi >= 170 then return 1.5 end
    if ppi >= 150 then return 1.25 end
    return 1
end

-- set in Settings > Displays: DMS names it by connector or by "desc:" and its description
function M.set_in_settings(m)
    local f = io.open((os.getenv("HOME") or "") .. "/.config/hypr/dms/outputs.lua")
    if not f then return false end
    local text = f:read("a") or ""
    f:close()
    for out in text:gmatch('output%s*=%s*"([^"]*)"') do
        if out ~= "" then
            if out == m.name then return true end
            local desc = out:match("^desc:(.*)$")
            if desc and desc ~= "" and m.description and m.description:find(desc, 1, true) then return true end
        end
    end
    return false
end

function M.apply(m)
    if not (m and m.name) or M.set_in_settings(m) then return end
    hl.monitor({ output = m.name, mode = "highres", position = "auto", scale = M.scale(m) })
end

hl.on("monitor.added", M.apply)
-- a config reload drops the rules made above: made again for the screens already there
local list = hl.get_monitors and hl.get_monitors() or {}
if type(list) == "table" then
    for _, m in pairs(list) do M.apply(m) end
end

return M
