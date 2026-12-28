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
-- Steam's menus and dialogs open where Steam puts them, by the mouse, and games where they ask, not
-- centred (owner 19 Dec: Steam opened windows away from the mouse). A game: Steam's (steam_app_<id>),
-- Proton through umu from Lutris or Heroic (steam_app_default, steam_app_umu-<id>), gamescope, or a
-- window that says it is one (Wayland content type "game", as SDL sets it). audit 20 Dec: only
-- steam_app_<number> and gamescope were known.
local function is_game(w)
    local class = w and w.class or ""
    return class:match("^steam_app_.+$") ~= nil or class == "gamescope" or (w and w.content_type) == "game"
end
hl.window_rule({ match = { class = "^(steam|com\\.valvesoftware\\.Steam|steam_app_.+|gamescope)$" }, center = false })
hl.window_rule({ match = { content = "game" }, center = false })
-- The password question stays in front, on every workspace: one click on the app that asked hid it behind
-- that app, which then waited for good (VM, 23 Dec). Its title is in the person's language: DMS keeps it the
-- same for this rule (packages/dms/debian/rules). Only in front: a password manager can still be clicked.
hl.window_rule({ match = { class = "^(dev\\.duxlabs\\.shell)$", title = "^(Authentication)$" }, pin = true })
-- A link clicked in another app brings the browser that opens it to the front, even from another desktop or
-- minimized: it opened behind, unseen (VM, 24 Dec). Only browsers: any app could come over a game else.
hl.window_rule({
    match = { class = "(?i)^(firefox|firefox-(esr|beta|devedition|nightly)|org\\.mozilla\\.firefox|librewolf|io\\.gitlab\\.librewolf-community"
        .. "|waterfox|net\\.waterfox\\.waterfox|floorp|one\\.ablaze\\.floorp|zen|app\\.zen_browser\\.zen|mullvad-?browser|net\\.mullvad\\.mullvadbrowser"
        .. "|chromium|chromium-browser|org\\.chromium\\.chromium|io\\.github\\.ungoogled_software\\.ungoogled_chromium|google-chrome|com\\.google\\.chrome"
        .. "|brave-browser|com\\.brave\\.browser|vivaldi|vivaldi-stable|com\\.vivaldi\\.vivaldi|microsoft-edge|com\\.microsoft\\.edge"
        .. "|opera|com\\.opera\\.opera|helium|net\\.imput\\.helium|org\\.gnome\\.epiphany|org\\.kde\\.falkon)$" },
    focus_on_activate = true,
})
-- The switch also moves the windows already open, not only new ones (owner 18 Dec: "Dynamic tiling
-- no funciona"). Only when it changed: DMS reloads Hyprland's config too, and a window floated or
-- tiled by hand stays as it is then. Apps that always float (hyprland.lua, DMS's own) stay floating.
local APPLIED = (os.getenv("HOME") or "") .. "/.cache/roninos/tiling.applied"
local ALWAYS_FLOAT = { "^org%.gnome%.Calculator$", "^gnome%-calculator$", "^galculator$", "^blueman%-manager$",
    "^xdg%-desktop%-portal", "^zoom$", "^org%.quickshell", "^dms", "^dev%.duxlabs" }
local function always_floats(class)
    for _, p in ipairs(ALWAYS_FLOAT) do if (class or ""):find(p) then return true end end
    return false
end
hl.on("config.reloaded", function()
    local want = tiling and "on" or "off"
    local f = io.open(APPLIED)
    local was = f and f:read("l")
    if f then f:close() end
    if was == want then return end
    local list = hl.get_windows and hl.get_windows() or {}
    for _, w in pairs(type(list) == "table" and list or {}) do
        -- a game or a full-screen window (2; 1 is maximized) keeps its place and size (review 20 Dec: tiled, a game
        -- asking for the whole screen was squeezed into half of it)
        -- nor a dialog, a child window or one of fixed size: Hyprland floats those itself when tiling
        -- (audit 20 Dec: the switch tiled them too). suggests_float comes from RoninOS's Hyprland.
        if not always_floats(w.class) and not is_game(w) and not w.suggests_float and (w.fullscreen or 0) < 2 then
            if want == "on" and w.floating then
                hl.dispatch(hl.dsp.window.float({ action = "disable", window = w }))
            elseif want == "off" and not w.floating then
                hl.dispatch(hl.dsp.window.float({ action = "enable", window = w }))
                hl.dispatch(hl.dsp.window.center({ window = w }))
            end
        end
    end
    os.execute("mkdir -p '" .. APPLIED:match("^(.*)/") .. "'")
    f = io.open(APPLIED, "w")
    if f then f:write(want, "\n"); f:close() end
end)

-- A window that asks for more than the screen holds (on a small or scaled screen) opens at 90% of
-- the free area instead, placed so that its title bar (drawn above the window) stays below the top bar.
local TITLE_BAR = 30 -- bar_height in titlebars.lua
hl.on("window.open", function(w)
    if not (w and w.floating and w.monitor and w.size) then return end
    -- a game asking for the whole screen keeps it: shrunk, the mouse missed what it drew (owner 19 Dec)
    local m, r = w.monitor, w.monitor.reserved or {}
    local scale = m.scale or 1
    if is_game(w) then
        -- at the screen's corner: Hyprland centres an X11 window that asks for 0,0 between the bar and
        -- the dock (3 pixels off in a VM, 23 Dec)
        local x, y = m.x or 0, m.y or 0
        if (w.fullscreen or 0) == 0 and w.at and (w.at.x ~= x or w.at.y ~= y) and w.size.x >= m.width / scale and w.size.y >= m.height / scale then
            hl.dispatch(hl.dsp.window.move({ x = x, y = y, window = w }))
        end
        return
    end
    -- a Wine program (Lutris, Heroic: class <name>.exe) asking for the whole screen is a game in a
    -- borderless window: it gets the whole screen, without a bar (audit 20 Dec); one in a window
    -- keeps its bar, which moves it
    if w.xwayland and (w.class or ""):match("%.exe$") and w.size.x >= m.width / scale and w.size.y >= m.height / scale then
        hl.dispatch(hl.dsp.window.fullscreen({ action = "set", window = w }))
        return
    end
    -- An X11 menu or tooltip has the place and the size its app gave it: moved or shrunk, its lines were not
    -- where the mouse clicked. override_redirect comes from RoninOS's Hyprland; in one without it, nil is no.
    if w.override_redirect then return end
    -- one that opens maximized or full screen has its place already
    if (w.fullscreen or 0) ~= 0 then return end
    local left, top = (m.x or 0) + (r.left or 0), (m.y or 0) + (r.top or 0)
    local free_w = math.floor(m.width / scale - (r.left or 0) - (r.right or 0))
    local free_h = math.floor(m.height / scale - (r.top or 0) - (r.bottom or 0) - TITLE_BAR)
    -- Hyprland tells every app it is maximized (so GTK draws no borders of its own). Firefox believes
    -- it, saves "maximized" and takes the size it is given, which for a floating window is its
    -- smallest (owner 19 Dec: Firefox opened at 296 pixels). A main window of it (not a dialog) that
    -- small gets 75% x 80% of the free area, centred. Its smallest size depends on its toolbar: 296x296
    -- on one PC, 548x296 on the same one later (owner 23 Dec). Picture-in-Picture, a window of its own
    -- too, is as small and stays (review 20 Dec): its title has no "Firefox" in it, a main window's
    -- has, private ones and other languages included; one without it is told by its shape, taller than
    -- wide, which a video is not.
    local c = w.class or ""
    local main = (w.title or ""):find("Firefox", 1, true) and (w.size.x < 500 or w.size.y < 400)
    if (c == "firefox" or c == "org.mozilla.firefox") and not w.suggests_float and (main or (w.size.x < 500 and w.size.y >= w.size.x)) then
        local width, height = math.floor(free_w * 0.75), math.floor(free_h * 0.8)
        hl.dispatch(hl.dsp.window.resize({ x = width, y = height, window = w }))
        hl.dispatch(hl.dsp.window.move({
            x = math.floor(left + (free_w - width) / 2), y = math.floor(top + TITLE_BAR + (free_h - height) / 2), window = w,
        }))
        return
    end
    -- One that fits is centred by Hyprland, which does not count the title bar above it: a tall one put its
    -- buttons under the top bar. An app that remembers its maximized size asks for the whole free area
    -- (Spotify, VM 25 Dec): it opens at 90% of it, as one restored from maximized does below.
    if w.size.x <= free_w and w.size.y <= free_h and not (w.size.x >= free_w and w.size.y >= free_h) then
        if w.size.y > free_h - TITLE_BAR and w.at and w.at.y < top + TITLE_BAR then
            hl.dispatch(hl.dsp.window.move({ x = w.at.x, y = top + TITLE_BAR, window = w }))
        end
        return
    end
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
        if w.class == "roninos-dialog" then return end  -- a question of Hyprland's is answered, not hidden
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
-- give one that still fills the screen 90% of it, centred. One too tall or too wide (Edge is given the
-- whole screen's height, 28 Dec: its bottom was 50 pixels under the edge) gets 90% of that side only; a
-- game keeps the size it had.
hl.on("window.fullscreen", function(w)
    if not (w and w.floating and w.fullscreen == 0 and w.monitor and w.at and w.size) then return end
    local m, r = w.monitor, w.monitor.reserved or {}
    local scale = m.scale or 1
    local left, top = (m.x or 0) + (r.left or 0), (m.y or 0) + (r.top or 0)
    local free_w = math.floor(m.width / scale - (r.left or 0) - (r.right or 0))
    local free_h = math.floor(m.height / scale - (r.top or 0) - (r.bottom or 0) - TITLE_BAR)
    local width, height = w.size.x, w.size.y
    local full = width >= free_w and height >= free_h
    if full or (not is_game(w) and (width > free_w or height > free_h)) then
        if full or width > free_w then width = math.floor(free_w * 0.9) end
        if full or height > free_h then height = math.floor(free_h * 0.9) end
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
