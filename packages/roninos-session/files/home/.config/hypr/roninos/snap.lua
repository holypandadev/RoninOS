-- RoninOS Snap Assistant (package roninos-snap), like Windows 11's: drag a window to an edge or a
-- corner to snap it to a half or a quarter, or to the top edge for the snap layouts; hover a
-- window's maximize button or press Super+Z for the layouts. The plugin reports window drags; the
-- overlay (roninos-snap.service, started with the session) does the rest.
local plugin = "/usr/lib/x86_64-linux-gnu/hyprland/plugins/libroninos-snap.so"
local f = io.open(plugin)
if not f then return end
f:close()
hl.plugin.load(plugin)

hl.bind("SUPER + Z", hl.dsp.exec_cmd("qs -p /usr/share/roninos/snap ipc call snap layouts"))
