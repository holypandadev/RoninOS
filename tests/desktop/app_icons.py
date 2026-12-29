"""An icon with a clipPath, as GNOME's own have, has no black square in the dock nor in the launcher; and GTK 3 apps
follow the shell's light and dark. The icon is guest/square-icon.svg: a circle of a colour nothing else has."""
import sys
import time

import common

CIRCLE = (255, 0, 200)


def test(d):
    def icon(name, image, area):
        """Looks at the four corners around the circle, where the clipPath reaches and the circle does not. In light
        mode, so what is behind the icon is not black."""
        left, top, right, bottom = area
        part = image.crop(area)
        spots = [(i % part.width, i // part.width) for i, p in enumerate(part.getdata()) if common.near(p, CIRCLE, 40)]
        if len(spots) < 100:
            d.missing(f"{name}: the icon is not on the screen ({len(spots)} pixels of its colour)")
            return
        xs, ys = sorted(x for x, _ in spots), sorted(y for _, y in spots)
        width, height = xs[-1] - xs[0] + 1, ys[-1] - ys[0] + 1
        if not 0.8 < width / height < 1.25 or len(spots) < 0.6 * width * height:
            d.missing(f"{name}: what has the icon's colour is not one circle ({width}x{height}, {len(spots)} pixels)")
            return
        x, y, reach = left + (xs[0] + xs[-1]) // 2, top + (ys[0] + ys[-1]) // 2, round(width / 80 * 54)
        image.crop((x - 2 * reach, y - 2 * reach, x + 2 * reach, y + 2 * reach)).resize((400, 400)).save(f"{d.out}/{name}-icon.png")
        corners = [image.getpixel((x + a * reach, y + b * reach)) for a in (-1, 1) for b in (-1, 1)]
        d.check(sum(max(c) <= 20 for c in corners) < 3, f"{name}: no black square behind the icon {corners}")

    d.install_more("python3-gi gir1.2-gtk-3.0 kcalc adwaita-icon-theme", recommends=False, t=900)
    said = d.root("cp /mnt/guest/square-icon.desktop /usr/share/applications/ && cp /mnt/guest/square-icon.svg /usr/share/icons/hicolor/scalable/apps/ "
                  "&& gtk-update-icon-cache -q /usr/share/icons/hicolor; echo rc=$?; dpkg-query -W libqt6svg6", 60)
    print("   icon and Qt SVG:", said, flush=True)
    if "rc=0" not in said:
        raise common.Stop("the icon was not installed")
    d.restart()
    d.log_in()
    time.sleep(12)

    d.open("python3 /mnt/guest/gtk3-window.py")
    if not d.window_opens("square-icon"):
        raise common.Stop("the GTK 3 window did not open")
    time.sleep(6)
    for mode in ("dark", "light"):
        d.shell_mode(mode)
        theme = d.setting(common.GTK_THEME)
        d.seen(f"gtk3-{mode}")
        d.check(theme == common.GTK_THEMES[mode], f"{mode}: GTK 3 apps get {common.GTK_THEMES[mode]} ({theme})")
    icon("dock", d.seen("dock"), (900, 1360, 1660, 1440))
    d.root("pkill -u 1000 -f gtk3-window[.]py; true", 15)
    time.sleep(2)
    d.user("dms ipc call launcher open", 20)
    time.sleep(4)
    d.keys(*"square")
    time.sleep(4)
    icon("launcher", d.seen("launcher"), (0, 45, 2560, 1350))
    d.user("dms ipc call launcher close", 20)


if __name__ == "__main__":
    sys.exit(common.run(test))
