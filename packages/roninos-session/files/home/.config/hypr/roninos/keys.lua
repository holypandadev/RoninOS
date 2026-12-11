-- RoninOS keys and pointer, like Windows and KDE.
-- The Windows key on its own (on release, so Super + another key still works) opens the app
-- launcher, the same one as the dock's launcher button.
local super_key = hl.dsp.exec_cmd("dms ipc call spotlight toggle")
hl.bind("SUPER + Super_L", super_key, { release = true, description = "App launcher" })
hl.bind("SUPER + Super_R", super_key, { release = true, description = "App launcher" })

-- Windows resize by dragging their edges and corners, with a grab area a little wider than the edge.
hl.config({ general = { resize_on_border = true, extend_border_grab_area = 12 } })
