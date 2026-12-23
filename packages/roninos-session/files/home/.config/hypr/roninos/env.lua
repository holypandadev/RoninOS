-- RoninOS look for every app: Hatter icons, the Bibata cursor, dark GTK and Qt.
-- (GTK apps read the icon theme from dconf: icon-theme='Hatter-kde-dark'.)
hl.env("XCURSOR_THEME", "Bibata-Modern-Classic")
hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_THEME", "Bibata-Modern-Classic")
hl.env("HYPRCURSOR_SIZE", "24")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "auto")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("QT_QPA_PLATFORMTHEME", "qt6ct")
hl.env("RONINOS_ICON_THEME", "Hatter-kde-dark")
-- Apps that run in a terminal (fish, Python): DMS opens them in $TERMINAL (else xterm, not installed).
-- x-terminal-emulator is GNOME Terminal's wrapper, which takes xterm's -e.
hl.env("TERMINAL", "x-terminal-emulator")

-- On an Nvidia GPU Qt's threaded render loop avoids stutter in the shell.
local function read(p) local f = io.open(p) if not f then return nil end local s = f:read("*l") f:close() return s end
for i = 0, 15 do
    if read("/sys/class/drm/card" .. i .. "/device/vendor") == "0x10de"
        and read("/sys/class/drm/card" .. i .. "/device/boot_vga") == "1"
        and not os.getenv("QSG_RENDER_LOOP") then
        hl.env("QSG_RENDER_LOOP", "threaded")
    end
end

-- An app a key opens goes to a group of its own, apart from the desktop's (run-app), as those the menu and
-- the dock open. The desktop's own commands need none.
local run_app = "/usr/lib/roninos/run-app"
if read(run_app) then
    local exec, own = hl.dsp.exec_cmd, { dms = true, qs = true, hyprctl = true, playerctl = true, wpctl = true, brightnessctl = true }
    hl.dsp.exec_cmd = function(cmd, ...)
        if type(cmd) == "string" and not own[cmd:match("^%s*(%S+)") or ""] then
            cmd = run_app .. " sh -c '" .. cmd:gsub("'", "'\\''") .. "'"
        end
        return exec(cmd, ...)
    end
end
