-- RoninOS window behaviour, like KDE: every window opens floating and centred at the size it asks
-- for; maximize from the title bar (or a double click on it) fills the screen above the dock.
-- RoninHub's "Dynamic tiling" switch (off by default) writes ~/.config/roninos/tiling.on and reloads
-- Hyprland: then new windows split the screen instead (the dwindle layout set in hyprland.lua).
local tiling = io.open((os.getenv("HOME") or "") .. "/.config/roninos/tiling.on")
if tiling then
    tiling:close()
else
    hl.window_rule({ match = { class = ".*" }, float = true, center = true })
end

-- Three desktops are always there, as in KDE, even with no windows on them (Hyprland otherwise keeps
-- only the ones in use). More are made as you go to them.
for i = 1, 3 do
    hl.workspace_rule({ workspace = tostring(i), persistent = true })
end

-- A window that asks for more than the screen holds (on a small or scaled screen) opens at 90% of
-- the free area instead, placed so that its title bar (drawn above the window) stays below the top bar.
local TITLE_BAR = 30 -- bar_height in titlebars.lua
hl.on("window.open", function(w)
    if not (w and w.floating and w.monitor and w.size) then return end
    local m, r = w.monitor, w.monitor.reserved or {}
    local scale = m.scale or 1
    local left, top = (m.x or 0) + (r.left or 0), (m.y or 0) + (r.top or 0)
    local free_w = m.width / scale - (r.left or 0) - (r.right or 0)
    local free_h = m.height / scale - (r.top or 0) - (r.bottom or 0) - TITLE_BAR
    if w.size.x <= free_w and w.size.y <= free_h then return end
    local width = math.floor(math.min(w.size.x, free_w * 0.9))
    local height = math.floor(math.min(w.size.y, free_h * 0.9))
    hl.dispatch(hl.dsp.window.resize({ x = width, y = height, window = w }))
    hl.dispatch(hl.dsp.window.move({
        x = math.floor(left + (free_w - width) / 2), y = math.floor(top + TITLE_BAR + (free_h - height) / 2), window = w,
    }))
end)

-- Minimize. Hyprland has no minimized state, so a minimized window goes to a hidden workspace
-- (special:minimized). The request comes from the app's own button (RoninOS patches Hyprland to
-- pass it on), from the title bar's button, or from the dock.
local HIDDEN = "special:minimized"

local function bring_back(w)
    hl.dispatch(hl.dsp.window.move({ window = w, workspace = hl.get_active_workspace(), follow = true }))
    hl.dispatch(hl.dsp.focus({ window = w }))
end

hl.on("window.minimize", function(w, minimized)
    if not w then return end
    if minimized then
        hl.dispatch(hl.dsp.window.move({ window = w, workspace = HIDDEN, follow = false }))
    elseif w.workspace and w.workspace.name == HIDDEN then
        bring_back(w)
    end
end)

-- Clicking a minimized window's icon in the dock focuses it on the hidden workspace: bring it back
-- to the workspace on screen instead of opening the hidden one over everything.
hl.on("window.active", function(w)
    if w and w.workspace and w.workspace.name == HIDDEN then
        bring_back(w)
    end
end)

-- A window restored from maximized can come back at the screen's corner, under the top bar (an app
-- that opened maximized has no earlier place to return to). Put it back inside the free area, and
-- give one that still fills the screen 90% of it, centred.
hl.on("window.fullscreen", function(w)
    if not (w and w.floating and w.fullscreen == 0 and w.monitor and w.at and w.size) then return end
    local m, r = w.monitor, w.monitor.reserved or {}
    local scale = m.scale or 1
    local left, top = (m.x or 0) + (r.left or 0), (m.y or 0) + (r.top or 0)
    local free_w = m.width / scale - (r.left or 0) - (r.right or 0)
    local free_h = m.height / scale - (r.top or 0) - (r.bottom or 0) - TITLE_BAR
    local width, height = w.size.x, w.size.y
    if width >= free_w and height >= free_h then
        width, height = math.floor(free_w * 0.9), math.floor(free_h * 0.9)
        hl.dispatch(hl.dsp.window.resize({ x = width, y = height, window = w }))
        hl.dispatch(hl.dsp.window.move({
            x = math.floor(left + (free_w - width) / 2), y = math.floor(top + TITLE_BAR + (free_h - height) / 2), window = w,
        }))
    elseif w.at.x < left or w.at.y < top + TITLE_BAR then
        hl.dispatch(hl.dsp.window.move({
            x = math.max(w.at.x, left), y = math.max(w.at.y, top + TITLE_BAR), window = w,
        }))
    end
end)
