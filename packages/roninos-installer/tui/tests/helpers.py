import html
import re
import time

PASSWORD = "Tr0ub4dor &3 sécret"


async def wait_for(pilot, cond, timeout=8.0, what="condition"):
    end = time.monotonic() + timeout
    while not cond():
        if time.monotonic() > end:
            raise AssertionError(f"timed out waiting for {what}")
        await pilot.pause(0.05)


def screen_text(app) -> str:
    """Everything visible on screen as plain text (the SVG screenshot without its tags)."""
    svg = app.export_screenshot()
    body = svg[svg.find("<g"):] if "<g" in svg else svg
    return html.unescape(re.sub(r"<[^>]+>", "", body)).replace("\xa0", " ")


async def type_text(pilot, text):
    for ch in text:
        await pilot.press("space" if ch == " " else ch)
