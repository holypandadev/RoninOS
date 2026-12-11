-- RoninOS keys and pointer, like Windows and KDE.
-- The Windows key on its own (on release, so Super + another key still works) opens the overview,
-- like GNOME's (roninos-snap, which listens for this event), or the app launcher without it.
local overview = io.open("/usr/share/roninos/snap/Overview.qml")
local super_key
if overview and hl.dsp.event then
    overview:close()
    super_key = hl.dsp.event("roninos:overview")
else
    super_key = hl.dsp.exec_cmd("dms ipc call spotlight toggle")
end
hl.bind("SUPER + Super_L", super_key, { release = true, description = "Overview" })
hl.bind("SUPER + Super_R", super_key, { release = true, description = "Overview" })

-- Windows resize by dragging their edges and corners, with a grab area a little wider than the edge.
hl.config({ general = { resize_on_border = true, extend_border_grab_area = 12 } })
