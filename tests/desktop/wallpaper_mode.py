"""With light or dark decided by the wallpaper, the shell, the title bar and GTK 3 apps go to the same mode, with and
without the shell's template for Hyprland. Then the bar's corners and buttons on a light and on a dark wallpaper, and
that changing the mode moves neither the windows nor the screens."""
import json
import re
import shlex
import sys
import time

from PIL import Image

import common

TERMINAL_KEYS = ("e", "x", "i", "t", "ret")


def light(colour):
    return sum(colour) / 3 > 150


def rgb(text):
    return tuple(int(text[i:i + 2], 16) for i in (1, 3, 5))


def test(d):
    # two plain gradients: RoninOS's own wallpapers change by themselves with the mode, which is not what is asked here
    for name, one, other in (("light", (238, 224, 190), (164, 198, 236)), ("dark", (58, 32, 78), (10, 14, 26))):
        row = Image.new("RGB", (256, 1))
        row.putdata([tuple(round(a + (b - a) * i / 255) for a, b in zip(one, other)) for i in range(256)])
        row.resize((2560, 1440), Image.Resampling.BICUBIC).save(f"{d.guest}/wallpaper-{name}.png")

    def wallpaper(name, wait=16):
        said = d.user(f"dms ipc call wallpaper set /mnt/guest/wallpaper-{name}.png", 20)
        print("   wallpaper", name, said, flush=True)
        if "SUCCESS" not in said:
            raise common.Stop(f"the wallpaper was not set: {said}")
        time.sleep(wait)

    def settings(**new):
        d.root("loginctl terminate-user tester; sleep 8", 40)
        said = d.root(f"python3 /mnt/guest/shell-settings.py {shlex.quote(json.dumps(new))}", 20)
        print("   settings", new, said, flush=True)
        if said != "written True":
            raise common.Stop("the shell's settings were not written")
        d.log_in()
        time.sleep(14)

    def together(name, mode):
        shell = d.user("dms ipc call theme getMode", 20).split()[-1:]
        if shell not in (["light"], ["dark"]):
            d.missing(f"{name}: the shell's mode ({shell})")
        else:
            d.check(shell == [mode], f"{name}: the shell goes to {mode} ({shell[0]})")
        theme = d.setting(common.GTK_THEME)
        d.check(theme == common.GTK_THEMES[mode], f"{name}: GTK 3 goes with the shell ({theme})")
        # the name of the theme is not enough: the colours written in it have to be the ones of now
        folder = f"/home/tester/.local/share/themes/{theme.strip(chr(39))}/gtk-3.0"
        said = d.root(f"for f in /home/tester/.config/gtk-3.0/dank-colors.css {folder}/gtk.css {folder}/gtk-dark.css; do "
                      "echo \"C=$(grep -oE 'define-color window_bg_color #[0-9a-fA-F]{6}' $f 2>/dev/null | tail -n 1 | grep -oE '#.*')\"; done", 20)
        found = re.findall(r"C=(#[0-9a-fA-F]{6})?", said)
        if len(found) != 3:
            d.missing(f"{name}: the colours of GTK 3 ({said})")
        else:
            good = bool(found[0]) and found[1] == found[0] and light(rgb(found[0])) == (mode == "light") and (mode == "light" or found[2] == found[0])
            d.check(good, f"{name}: GTK 3 has the shell's colours of now, {mode} ({found})")
        d.title_bar(name, mode)

    def buttons(name):
        """How many drawings there are on the right of the bar, in the screenshot title_bar() made."""
        image, box = Image.open(f"{d.out}/{name}-0.png").convert("RGB"), d.window("kcalc")
        row = box and d.title_bar_row(image, box)
        if row is None:
            d.missing(f"{name}: the buttons, with no bar to look at")
            return
        x, _, w, _ = box
        colour, count, gap = image.getpixel((x + w // 4, row + 15)), 0, 9
        for a in range(x + w - 170, x + w - 6):
            if any(abs(sum(image.getpixel((a, b))) - sum(colour)) > 150 for b in range(row + 6, row + 24)):
                count += gap > 5
                gap = 0
            else:
                gap += 1
        d.check(count == 3, f"{name}: three buttons on the bar ({count})")

    d.install_more("kcalc python3-gi gir1.2-gtk-3.0", recommends=False, t=900)
    for template in (True, False):
        settings(currentThemeName="dynamic", matugenSmartMode=True, matugenTemplateHyprland=template)
        name = "template" if template else "no-template"
        wallpaper("dark")
        d.open_kcalc()
        together(f"{name}-1-dark", "dark")
        for turn, mode in enumerate(("light", "dark", "light"), 2):
            wallpaper(mode)
            together(f"{name}-{turn}-{mode}", mode)
        d.close_kcalc()

    # what is seen: a GTK 3 window that stays open while the wallpaper changes the mode
    wallpaper("dark")
    d.open("python3 /mnt/guest/gtk3-window.py")
    if not d.window_opens("square-icon"):
        raise common.Stop("the GTK 3 window did not open")
    time.sleep(6)
    for turn, mode in enumerate(("dark", "light", "dark", "light"), 1):
        if turn > 1:
            wallpaper(mode)
        name = f"window-{turn}-{mode}"
        said = re.findall(r"C=(#[0-9a-fA-F]{6})", d.root("echo \"C=$(grep -oE 'define-color window_bg_color #[0-9a-fA-F]{6}' "
                                                         "/home/tester/.config/gtk-3.0/dank-colors.css | tail -n 1 | grep -oE '#.*')\"", 15))
        image, box = d.seen(name), d.window("square-icon")
        if not said or not box:
            d.missing(f"{name}: the shell's colour {said}, the window {box}")
            continue
        # near the window's bottom, where it has nothing on it
        shown = image.getpixel((box[0] + box[2] // 2, box[1] + box[3] - 30))
        d.check(common.near(shown, rgb(said[0]), 8) and light(shown) == (mode == "light"),
                f"{name}: the open GTK 3 window has the colour of now ({shown}, the shell's is {rgb(said[0])})")
    d.root("pkill -u 1000 -f gtk3-window[.]py; true", 15)
    time.sleep(2)

    # by hand, without the template; and the corners of the light bar on both wallpapers
    settings(currentThemeName="custom", matugenSmartMode=False, matugenTemplateHyprland=False)
    d.open_kcalc()
    for mode in ("dark", "light"):
        d.shell_mode(mode)
        together(f"by-hand-{mode}", mode)
    maximize = "dispatch 'hl.dsp.window.fullscreen({ mode = \"maximized\", action = \"toggle\" })'"
    for name in ("light", "dark"):
        wallpaper(name, 8)
        d.title_bar(f"on-{name}-normal", "light")
        buttons(f"on-{name}-normal")
        d.hyprctl(maximize)
        time.sleep(3)
        d.title_bar(f"on-{name}-maximized", "light")
        buttons(f"on-{name}-maximized")
        d.hyprctl(maximize)
        time.sleep(3)
        d.key("meta_l+t")       # a terminal takes the focus: this one is to be looked at
        time.sleep(6)
        d.hyprctl("dispatch 'hl.dsp.window.move({ x = 60, y = 900 })'")
        time.sleep(2)
        d.seen(f"on-{name}-without-focus")
        d.keys(*TERMINAL_KEYS)
        time.sleep(3)

    def screens():
        return [[m[k] for k in ("name", "x", "y", "width", "height", "scale")] for m in d.json("monitors")]

    window, before, moved = d.window("kcalc"), screens(), []
    if not window:
        raise common.Stop("KCalc is not open")
    for mode in ("dark", "light") * 3:
        d.shell_mode(mode, 1)
        now = d.window("kcalc")
        if now != window:
            moved.append(now)
    time.sleep(12)
    d.check(not moved and d.window("kcalc") == window, f"six changes: the window does not move ({window}, {moved})")
    d.check(screens() == before, f"six changes: the screens stay as they were ({before})")
    d.title_bar("six-changes", "light")
    buttons("six-changes")

    # another scale on the big screen. The bar is to be looked at; here, only that the change does not touch the screens
    big = before[0][0]
    d.user(f"echo 'hl.monitor({{ output = \"{big}\", mode = \"preferred\", position = \"0x0\", scale = 1.25 }})' >> ~/.config/hypr/dms/outputs.lua; hyprctl reload", 20)
    time.sleep(5)
    scaled = screens()
    if scaled[0][0] != big or scaled[0][5] != 1.25:
        raise common.Stop(f"the scale was not set: {scaled}")
    d.seen("scale-light")
    d.shell_mode("dark")
    d.seen("scale-dark")
    d.check(screens() == scaled, f"with another scale, changing the mode does not touch the screens ({scaled})")
    print("   the shell's errors:", d.root("journalctl _UID=1000 -b --no-pager | grep -iE 'TypeError|ReferenceError|Failed to refresh gtk' | tail -n 8", 30), flush=True)
    print("   Hyprland's configuration errors:", d.hyprctl("configerrors"), flush=True)


if __name__ == "__main__":
    sys.exit(common.run(test))
