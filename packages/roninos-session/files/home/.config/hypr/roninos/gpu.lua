-- RoninOS: on the basic Nvidia driver (nouveau) the mouse pointer drawn by the graphics card
-- flickers, worst with two screens at different refresh rates (owner's RTX 3080, 18 Dec): Hyprland
-- draws it itself there. Nvidia's own driver and the others keep the faster hardware pointer.
local drm = os.getenv("RONINOS_DRM") or "/sys/class/drm"
for i = 0, 15 do
    local f = io.open(drm .. "/card" .. i .. "/device/uevent")
    if f then
        local text = f:read("a") or ""
        f:close()
        if text:find("DRIVER=nouveau", 1, true) then
            hl.config({ cursor = { no_hardware_cursors = true } })
            break
        end
    end
end
