-- Runs the RoninOS Hyprland config outside Hyprland and prints what Hyprland would get:
-- the merged hl.config values, the hyprbars buttons and the windows without a hyprbars bar.
-- Usage (from ~/.config/hypr): lua5.4 hl-dump.lua hyprland.lua
local cfg, buttons, nobar, floats, tiles, events, env, binds, persistent = {}, {}, {}, {}, {}, {}, {}, {}, {}
local bcolors = {}
local handlers, nocenter, execs, dispatched, sized = {}, {}, {}, {}, {}
local running = false   -- true while HL_RUN's handlers run
-- HL_MONITORS: the screens hl.get_monitors() gives, as a Lua table expression
local monitors = os.getenv("HL_MONITORS") and load("return " .. os.getenv("HL_MONITORS"))() or {}
-- HL_WINDOWS: the windows hl.get_windows() gives, the same way
local windows = os.getenv("HL_WINDOWS") and load("return " .. os.getenv("HL_WINDOWS"))() or {}
local function merge(dst, src) for k, v in pairs(src) do if type(v) == "table" and type(dst[k]) == "table" then merge(dst[k], v) else dst[k] = v end end end
local function proxy() return setmetatable({}, { __index = function() return proxy() end, __call = function() return proxy() end }) end
hl = setmetatable({
  config = function(t) merge(cfg, t) end,
  window_rule = function(r)
    -- a rule on the content type, not a class, shows as content:<type>
    if r.match and not r.match.class and r.match.content then r.match.class = "content:" .. r.match.content end
    if r["hyprbars:no_bar"] then nobar[#nobar + 1] = r.match.class .. (r.match.title and ("@" .. r.match.title) or "") end
    if r.float and r.match and r.match.class and not r.match.title then floats[#floats + 1] = r.match.class end
    if r.focus_on_activate then print("activate=" .. r.match.class) end
    if r.tile then tiles[#tiles + 1] = r.match.class end
    if r.center == false then nocenter[#nocenter + 1] = r.match.class end
    if r.size then sized[#sized + 1] = r.match.class .. (r.match.title and ("@" .. r.match.title) or "") .. " " .. tostring(r.size[1]) .. " " .. tostring(r.size[2]) end
  end,
  workspace_rule = function(r) if r.persistent then persistent[#persistent + 1] = r.workspace end end,
  on = function(ev, fn) events[#events + 1] = ev; handlers[ev] = handlers[ev] or {}; table.insert(handlers[ev], fn); return proxy() end,
  exec_cmd = function(c) execs[#execs + 1] = c end,
  dispatch = function(d) dispatched[#dispatched + 1] = d end,
  -- dispatchers record their name: hl.dsp.window.resize(...) -> "window.resize"
  dsp = setmetatable({}, { __index = function(_, a)
    local f = function() return a end
    -- one given a window also prints "target <name> <class>"
    return setmetatable({}, { __index = function(_, b) return function(t)
      local name = a .. "." .. b
      -- HL_SHOW_ARGS: a resize also prints "resize <x> <y>"
      if os.getenv("HL_SHOW_ARGS") and running and name == "window.resize" and type(t) == "table" then print("resize " .. tostring(t.x) .. " " .. tostring(t.y)) end
      -- and a move "move <workspace>" (the active one shows as "active")
      -- (only those the event's handlers make, not the key bindings')
      if os.getenv("HL_SHOW_ARGS") and running and name == "window.move" and type(t) == "table" then
        print("move " .. (type(t.workspace) == "table" and "active" or tostring(t.workspace)) .. " follow=" .. tostring(t.follow))
        if t.x then print("move to " .. tostring(t.x) .. " " .. tostring(t.y)) end
      end
      if type(t) == "table" and type(t.window) == "table" then
        return setmetatable({ name = name, class = t.window.class }, { __tostring = function(d) return d.name end })
      end
      return name
    end end, __call = f })
  end }),
  get_monitors = function() return monitors end,
  get_windows = function() return windows end,
  -- HL_CURSOR: where the mouse is, the same way
  get_cursor_pos = function() return os.getenv("HL_CURSOR") and load("return " .. os.getenv("HL_CURSOR"))() or nil end,
  env = function(k, v) env[#env + 1] = k .. "=" .. v end,
  bind = function(keys, _, opts) binds[#binds + 1] = keys .. ((opts and opts.release) and " release" or "") end,
  plugin = setmetatable({ load = function() end, hyprbars = { add_button = function(b) buttons[#buttons + 1] = b.icon .. "@" .. b.action; bcolors[#bcolors + 1] = b.fg_color .. " on " .. b.bg_color end } }, { __index = function() return proxy() end }),
}, { __index = function() return proxy() end })
-- the plugin file is "there", as on the installed system
local real_open = io.open
io.open = function(p, ...) if p:match("libhyprbars%.so$") then return { close = function() end } end return real_open(p, ...) end
setmetatable(_G, { __index = function(_, k) error("undefined global '" .. tostring(k) .. "'", 2) end })
dofile(arg[1])
local g, d, b = cfg.general or {}, cfg.decoration or {}, (cfg.plugin or {}).hyprbars or {}
print("border_size=" .. tostring(g.border_size))
local i = cfg.input or {}
print("kb_layout=" .. tostring(i.kb_layout))
print("no_warps=" .. tostring((cfg.cursor or {}).no_warps))
print("drag_center_window=" .. tostring((cfg.binds or {}).drag_center_window))
print("kb_variant=" .. tostring(i.kb_variant))
print("kb_options=" .. tostring(i.kb_options))
print("active_opacity=" .. tostring(d.active_opacity))
print("inactive_opacity=" .. tostring(d.inactive_opacity))
print("bar_text_align=" .. tostring(b.bar_text_align))
print("bar_color=" .. tostring(b.bar_color) .. " text=" .. tostring(b["col.text"]))
print("button_colors=" .. table.concat(bcolors, ", "))
print("buttons=" .. table.concat(buttons, " "))
for _, b in ipairs(buttons) do print("button=" .. b) end
print("bar_text_font=" .. tostring(b.bar_text_font))
print("bar_part_of_window=" .. tostring(b.bar_part_of_window))
print("background_color=" .. tostring((cfg.misc or {}).background_color))
print("float=" .. table.concat(floats, " "))
print("tile=" .. table.concat(tiles, " "))
print("events=" .. table.concat(events, " "))
print("persistent=" .. table.concat(persistent, " "))
for _, e in ipairs(env) do print("env " .. e) end
print("no_bar=" .. table.concat(nobar, " "))
print("resize_on_border=" .. tostring(g.resize_on_border))
for _, k in ipairs(binds) do print("bind " .. k) end
local e = cfg.ecosystem or {}
print("no_update_news=" .. tostring(e.no_update_news))
print("no_donation_nag=" .. tostring(e.no_donation_nag))
print("no_hardware_cursors=" .. tostring((cfg.cursor or {}).no_hardware_cursors))
print("no_center=" .. table.concat(nocenter, " "))
for _, x in ipairs(sized) do print("size_rule=" .. x) end
-- HL_RUN="event": run that event's handlers with the window or monitor HL_ARG gives (a Lua table
-- expression, e.g. "{ class = 'steam_app_1', floating = true, ... }"), then print what they did
local run = os.getenv("HL_RUN")
if run then
  local arg_ = os.getenv("HL_ARG") and load("return " .. os.getenv("HL_ARG"))() or nil
  -- HL_ARG2: the event's second value (window.minimize's true or false)
  local arg2 = os.getenv("HL_ARG2") and load("return " .. os.getenv("HL_ARG2"))() or nil
  running = true
  for _, fn in ipairs(handlers[run] or {}) do if type(fn) == "function" then fn(arg_, arg2) end end
  for _, d in ipairs(dispatched) do print("dispatch " .. tostring(d)) end
  for _, d in ipairs(dispatched) do if type(d) == "table" then print("target " .. d.name .. " " .. tostring(d.class)) end end
  for _, c in ipairs(execs) do print("exec " .. c) end
end
