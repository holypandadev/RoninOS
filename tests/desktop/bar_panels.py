"""One click changes the bar's panel: with one open, a click on another's button must open that one.

First each panel alone, to know how it looks; then the 12 ways to go from one to another."""
import json
import re
import sys
import time

from PIL import Image, ImageChops

import common

BUTTONS = {"monitor": 2330, "clock": 1247, "notifications": 2449, "control": 2490}      # x, on the bar
LOG = "/var/tmp/panel.log"
SIZE = (430, 228)


def test(d):
    known = {}

    def look(shot):
        return Image.open(shot).convert("L").crop((840, 90, 2560, 1000)).resize(SIZE)

    def difference(a, b):
        return round(100 * sum(ImageChops.difference(a, b).histogram()[10:]) / (SIZE[0] * SIZE[1]), 2)

    def layer():
        return "dms:popout" in d.layers()

    def open_panel(name):
        """The panel on the screen: one of BUTTONS, 'none', or '?' when it is not clear."""
        now, up = look(d.shot(name)), layer()
        near = sorted((difference(now, v), k) for k, v in known.items())
        print("      ", name, "layer" if up else "no layer", near, flush=True)
        which = near[0][1] if near[0][0] <= 3 and near[1][0] - near[0][0] >= 3 else "?"
        return which if up == (which != "none") else "?"

    def count(pattern):
        return int(re.sub(r"\D", "", d.root(f"grep -c '{pattern}' {LOG}; true", 15)) or 0)

    def press(name):
        d.move(BUTTONS[name] - 4, 20)
        time.sleep(0.5)
        d.move(BUTTONS[name], 20)
        time.sleep(0.5)
        d.click()
        time.sleep(1.6)

    ignored = []

    def close(after=None):
        """Esc closes the panel. After a change, one that ignores Esc is counted, with a screenshot, and a click on
        an empty spot of the bar closes it: where the keyboard goes when the panel changes is a fault still open."""
        for _ in range(4):
            if not layer():
                return True
            d.key("esc")
            time.sleep(1.5)
        if layer() and after:
            ignored.append(after)
            d.shot(f"esc-ignored-{after}")
            print(f"   {after}: Esc did not close the panel; a click on the bar", flush=True)
            d.move(600, 20)
            time.sleep(0.5)
            d.click()
            time.sleep(1.6)
        return not layer()

    # the panel's log to a file, the CPU widget on the bar, and a still white window behind the panels
    print(d.root("D=/home/tester/.config/systemd/user/dms.service.d; mkdir -p $D; "
                 f"printf '[Service]\\nStandardOutput=append:{LOG}\\nStandardError=append:{LOG}\\n' > $D/log.conf; "
                 f"chown -R tester: /home/tester/.config/systemd; touch {LOG}; chown tester: {LOG}"))
    print(d.user("systemctl --user daemon-reload; systemctl --user stop dms; python3 /mnt/guest/add-cpu-widget.py; systemctl --user start dms; echo started=$?"))
    time.sleep(18)
    d.user("setsid -f python3 /mnt/guest/window.py > /tmp/window.log 2>&1 < /dev/null", 20)
    time.sleep(6)
    lines = count("")
    d.check(lines > 5, f"the panel's log can be read ({lines} lines)")
    d.move(1300, 1100)
    time.sleep(1)
    d.check(close(), "no panel is open at the start")

    def backdrop():
        found = json.loads(d.hyprctl("clients -j | jq -c '[.[]|select(.title==\"backdrop\")|[.address,.at[0],.at[1],.size[0],.size[1]]]'"))
        return found[0] if found else ["", 0, 0, 0, 0]
    address = backdrop()[0]
    for change in ("resize({ x = 1690, y = 920", "move({ x = 850, y = 80"):
        d.hyprctl(f"""dispatch "hl.dsp.window.{change}, window = 'address:{address}' }})\"""")
        time.sleep(1)
    _, x, y, w, h = backdrop()
    print("   backdrop", x, y, w, h)
    if not (address and x <= 870 and y <= 95 and x + w >= 2530 and y + h >= 980):
        raise common.Stop("the white window is not behind the panels")

    d.move(1300, 1100)
    time.sleep(1)
    known["none"] = look(d.shot("alone-none"))
    unclear = []
    for name in BUTTONS:
        press(name)
        up, now = layer(), look(d.shot(f"alone-{name}"))
        apart = {k: difference(now, v) for k, v in known.items()}
        known[name] = now
        if not d.check(up and min(apart.values()) >= 5, f"alone: a click on {name} opens a panel unlike the others (layer {up}) {apart}"):
            unclear.append(name)
        d.check(close(), f"alone: Esc closes {name}")
    if unclear:
        raise common.Stop(f"these panels cannot be told apart: {unclear}")

    warned = failed = doubtful = total = 0
    last = None  # the change just made
    for first in BUTTONS:
        for second in BUTTONS:
            if first == second:
                continue
            if not d.check(close(last), f"{first} to {second}: starts with no panel"):
                continue
            loops = count("Binding loop detected for property")
            press(first)
            before = open_panel(f"{first}-{second}-before")
            loop = count("Binding loop detected for property") > loops
            press(second)
            after = open_panel(f"{first}-{second}-after")
            total += 1
            warned += loop
            failed += after != second
            doubtful += "?" in (before, after)
            print(f"   {first} to {second}: before {before}, after {after}; {'with' if loop else 'no'} binding loop when the first opened", flush=True)
            d.check(before == first, f"{first} to {second}: the first one was open")
            last = f"{first}-{second}"
    d.check(close(last), "the last panel closes")
    print(f"ESC ignored={len(ignored)}", flush=True)
    print(f"PANELS changes={total} failed={failed} with-loop={warned} doubtful={doubtful}", flush=True)
    if total != 12 or doubtful:
        raise common.Stop(f"{total} changes measured of 12, {doubtful} doubtful")
    d.check(failed == 0, f"one click always changes the panel ({failed} of {total} did not)")


if __name__ == "__main__":
    sys.exit(common.run(test))
