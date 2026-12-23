-- RoninOS: every screen at its own resolution (its preferred mode) and, at that, its highest refresh
-- rate (the preferred mode is often 60 Hz on a 144 Hz monitor), at a scale from its pixel density
-- (Hyprland's own guess is 1.5 from 140 pixels per inch: a 15.6" 1080p screen, 141, came up with
-- everything far too big). Owner's PC, 18 Dec. Not Hyprland's "highres": it took a 5120x2160 mode
-- a virtual machine's screen offers, as some TVs do. A screen set in Settings > Displays (DMS writes
-- dms/outputs.lua) keeps what was set there.
local M = {}

-- the screen's own resolution and the highest refresh rate it has at it (nil: no list of modes)
function M.native(m)
    local modes = type(m.available_modes) == "table" and m.available_modes or {}
    local pref
    for _, x in ipairs(modes) do if x.preferred then pref = x break end end
    pref = pref or modes[1]
    if not pref then return nil end
    local best = pref
    for _, x in ipairs(modes) do
        if x.width == pref.width and x.height == pref.height and (x.refresh_rate or 0) > (best.refresh_rate or 0) then best = x end
    end
    return best.width, best.height, best.refresh_rate or 0
end

function M.mode(m)
    local w, h, r = M.native(m)
    if not w then return "preferred" end
    return string.format("%dx%d@%.2f", w, h, r)
end

function M.scale(m)
    local w, h = tonumber(m.physical_width) or 0, tonumber(m.physical_height) or 0
    local pw, ph = M.native(m)
    pw, ph = tonumber(pw or m.width) or 0, tonumber(ph or m.height) or 0
    if w <= 0 or h <= 0 or pw <= 0 or ph <= 0 then return 1 end  -- no size given (TVs, projectors)
    if M.shape_only(w, h) then return 1 end
    local ppi = math.sqrt(pw * pw + ph * ph) / (math.sqrt(w * w + h * h) / 25.4)
    local want = ppi >= 220 and 2 or ppi >= 170 and 1.5 or ppi >= 150 and 1.25 or 1
    return M.whole(pw, ph, want)
end

-- Some TVs and projectors give their shape for their size: 16:9, 16:10, 4:3 or 5:4, in centimetres
-- or millimetres (160x90 mm would be a 7" screen, at scale 2). Taken as no size (review 20 Dec; 4:3
-- and 5:4, audit 20 Dec). A real screen that size is big enough to be at 1 anyway.
function M.shape_only(w, h)
    for _, s in ipairs({ { 16, 9 }, { 16, 10 }, { 160, 90 }, { 160, 100 }, { 1600, 900 }, { 1600, 1000 },
                         { 4, 3 }, { 5, 4 }, { 40, 30 }, { 50, 40 }, { 400, 300 }, { 500, 400 } }) do
        if w == s[1] and h == s[2] then return true end
    end
    return false
end

-- Hyprland takes a scale in 1/120 steps that leaves whole pixels, and warns in red otherwise
-- (2560x1600 at 1.5 is 1706.67 wide): the nearest one that does, the smaller on a tie
function M.whole(pw, ph, want)
    local k0 = math.floor(want * 120 + 0.5)
    for d = 0, 120 do
        for _, k in ipairs({ k0 - d, k0 + d }) do
            if k >= 120 and (pw * 120) % k == 0 and (ph * 120) % k == 0 then return k % 120 == 0 and k // 120 or k / 120 end
        end
    end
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
    hl.monitor({ output = m.name, mode = M.mode(m), position = "auto", scale = M.scale(m) })
end

-- (M.x11_primary is defined below; it is looked up when a screen comes)
hl.on("monitor.added", function(m)
    M.apply(m)
    if not M.x11_primary then return end
    M.desktops()
    M.x11_primary()
    M.settle()  -- a screen can come just after hyprland.start
end)
-- a config reload drops the rules made above: made again for the screens already there
local list = hl.get_monitors and hl.get_monitors() or {}
if type(list) == "table" then
    for _, m in pairs(list) do M.apply(m) end
end

-- The main screen (Settings > Displays > Main screen writes its name here): desktops 1-3 live on it
-- (M.desktops) and the focus starts there, so apps open on it. None chosen, or the chosen one not plugged in: the
-- focus starts on the best screen, the one with the highest refresh rate and then the most pixels
-- (owner 20 Dec: a 1440p monitor at 144 Hz over a 4K TV at 60 Hz).
local function read_primary()
    local f = io.open((os.getenv("HOME") or "") .. "/.config/roninos/primary-screen")
    if not f then return nil end
    local name = (f:read("l") or ""):match("^%s*(.-)%s*$")
    f:close()
    return name ~= "" and name or nil
end
M.primary = read_primary()

function M.best(list)
    local best, key
    for _, m in pairs(list or {}) do
        local w, h, r = M.native(m)
        -- whole hertz: 143.91 and 144 are the same rate
        local k = { math.floor((tonumber(r or m.refresh_rate) or 0) + 0.5), (tonumber(w or m.width) or 0) * (tonumber(h or m.height) or 0) }
        if not key or k[1] > key[1] or (k[1] == key[1] and k[2] > key[2]) then best, key = m, k end
    end
    return best and best.name
end

-- the main screen if it is plugged in, else the best one (audit 20 Dec: an unplugged main screen kept
-- the focus and Xwayland's primary output pointing at nothing)
function M.main_or_best(list)
    local want = read_primary()
    for _, m in pairs(list or {}) do
        if want and m.name == want then return want end
    end
    return M.best(list)
end

-- Three desktops are always there on every screen, as in KDE, even with no windows on them (Hyprland
-- otherwise keeps only the ones in use): 1-3 on the main screen, 4-6 on the next one, 7-9 on a third
-- (owner 23 Dec: only the main screen had them). More are made as you go to them.
local EACH = 3
M.kept = 0 -- how many of them are kept now
M.first = {} -- screen name: its first one
function M.desktops(gone)
    if not hl.workspace_rule then return end
    local list = {}
    for _, m in pairs(hl.get_monitors and hl.get_monitors() or {}) do
        if m.name and m.name ~= gone then list[#list + 1] = m end
    end
    if #list == 0 then
        -- before the first screen is there (Hyprland reads its config first)
        for i = 1, EACH do
            hl.workspace_rule({ workspace = tostring(i), monitor = M.primary, persistent = true, default = M.primary and i == 1 })
        end
        M.kept = math.max(M.kept, EACH)
        return
    end
    local main = M.main_or_best(list)
    table.sort(list, function(a, b)
        if (a.name == main) ~= (b.name == main) then return a.name == main end
        return (tonumber(a.id) or 0) < (tonumber(b.id) or 0)
    end)
    local n = 0
    for _, m in ipairs(list) do
        for i = 1, EACH do
            n = n + 1
            if i == 1 then M.first[m.name] = n end
            hl.workspace_rule({ workspace = tostring(n), monitor = m.name, persistent = true, default = i == 1 })
        end
    end
    -- a screen was taken away: its desktops go once they are empty
    for i = n + 1, M.kept do hl.workspace_rule({ workspace = tostring(i), persistent = false }) end
    M.kept = n
end

-- Another main screen chosen in Settings (it reloads Hyprland): desktops 1-3 leave for it, and
-- Hyprland opens an empty one of its own (7) on the screen they left. Back to that screen's first.
function M.no_strays()
    local now
    for _, m in pairs(hl.get_monitors and hl.get_monitors() or {}) do
        if m.focused then now = m.name end
    end
    for _, m in pairs(hl.get_monitors and hl.get_monitors() or {}) do
        local w = m.active_workspace
        if now and m.name ~= now and M.first[m.name] and w and (tonumber(w.id) or 0) > M.kept and w.windows == 0 then
            hl.dispatch(hl.dsp.focus({ workspace = tostring(M.first[m.name]) }))
            hl.dispatch(hl.dsp.focus({ monitor = now }))
        end
    end
end

-- X11 apps and games (Wine/Proton) take Xwayland's primary output as the main screen: its
-- resolutions are the ones a game offers. It was the other screen (owner 19 Dec: Deadlock offered
-- 1920x1080 at 60 Hz on the 2560x1440 one). Set when Hyprland starts (Xwayland may still be coming
-- up: tried for 10 s), when a screen is plugged in and when the config is reloaded (Settings'
-- Main screen does that). One try at a time: an older one stops when a newer one starts, so the
-- screen asked for last wins (review 20 Dec).
function M.x11_primary()
    -- read again: Settings may have changed the main screen since the session started
    local target = M.main_or_best(hl.get_monitors and hl.get_monitors())
    if not (target and target:match("^[%w%-_.]+$")) then return end
    -- (the name is checked above: nothing in it the shell would read)
    hl.exec_cmd("sh -c 'f=${XDG_RUNTIME_DIR:-/tmp}/roninos-x11-primary; echo $$ > \"$f\"; " ..
        "for i in $(seq 40); do [ \"$(cat \"$f\" 2>/dev/null)\" = $$ ] || exit 0; " ..
        "xrandr --output " .. target .. " --primary 2>/dev/null && exit 0; sleep 0.25; done'")
end
hl.on("config.reloaded", function()
    -- the desktops move just after this event
    if hl.timer then hl.timer(function() M.no_strays() M.settle() end, { timeout = 300, type = "oneshot" }) end
    M.settle()
    M.x11_primary()
end)
hl.on("monitor.removed", function(m) M.desktops(m and m.name); M.x11_primary() end)
-- The middle of a screen, in the desktop's own coordinates (turned on its side: width and height swapped)
function M.middle(m)
    local w, h, scale = tonumber(m.width) or 0, tonumber(m.height) or 0, tonumber(m.scale) or 1
    if (tonumber(m.transform) or 0) % 2 == 1 then w, h = h, w end
    if scale <= 0 then scale = 1 end
    return math.floor((tonumber(m.x) or 0) + w / scale / 2), math.floor((tonumber(m.y) or 0) + h / scale / 2)
end
-- The mouse too: it starts on the first screen, and with cursor.no_warps focusing another leaves it
-- there, so the first move of the mouse took the focus back (review 23 Dec)
function M.start_on(target)
    if not target then return end
    hl.dispatch(hl.dsp.focus({ monitor = target }))
    for _, m in pairs(hl.get_monitors() or {}) do
        if m.name == target and hl.dsp.cursor and hl.dsp.cursor.move then
            local x, y = M.middle(m)
            hl.dispatch(hl.dsp.cursor.move({ x = x, y = y }))
        end
    end
end
-- Hyprland itself has just started (config reloads keep its age): a main screen plugged in later
-- moves nobody's mouse
function M.starting()
    local function read(path) local f = io.open(path); if not f then return "" end; local t = f:read("a") or ""; f:close(); return t end
    local up = tonumber(read("/proc/uptime"):match("^[%d.]+"))
    local rest, n, born = read("/proc/self/stat"):match("^.*%)%s+(.*)$") or "", 2, nil
    for field in rest:gmatch("%S+") do n = n + 1; if n == 22 then born = tonumber(field); break end end
    return up ~= nil and born ~= nil and up - born / 100 < 10
end
-- Hyprland puts the mouse in the middle of a screen, and there again as it shares out the desktops: in
-- the middle of another one, nobody has touched it yet
function M.settle()
    if not (hl.get_monitors and hl.get_cursor_pos and M.starting()) then return end
    local c, list = hl.get_cursor_pos(), hl.get_monitors() or {}
    if type(c) ~= "table" or type(c.x) ~= "number" or type(c.y) ~= "number" then return end
    local target = M.main_or_best(list)
    for _, m in pairs(list) do
        local x, y = M.middle(m)
        if m.name ~= target and math.abs(c.x - x) <= 1 and math.abs(c.y - y) <= 1 then M.start_on(target) return end
    end
end
hl.on("hyprland.start", function()
    M.start_on(M.main_or_best(hl.get_monitors and hl.get_monitors()))
    M.x11_primary()
end)
M.desktops()

return M
