#!/usr/bin/env python3
"""svg-artwork-box.py <icon.svg> <min margin> <min size>: checks an app icon leaves the usual margin.
The artwork's box is taken from every path's points (control points included, so the box can
only come out larger than the drawing) and every image's frame, after the translate/scale
transforms of its groups. An image counts by its frame, so an embedded PNG must be cropped to
its own outline (no transparent border); that is checked too when it is a data: PNG.
Fails unless every side keeps <min margin> of the canvas free and the artwork's larger side
still spans <min size> of it. Prints the box as fractions of the canvas."""
import base64, re, struct, sys, zlib
import xml.etree.ElementTree as ET


def check_png(data):
    """Fails when an 8-bit RGBA PNG has a fully transparent outer row or column."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        sys.exit("embedded image is not a PNG")
    pos, idat, head = 8, b"", None
    while pos < len(data):
        n, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + n]
        if kind == b"IHDR":
            head = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            idat += body
        pos += 12 + n
    w, h, depth, colour, _, _, interlace = head
    if depth != 8 or colour != 6 or interlace:
        sys.exit("embedded PNG must be 8-bit RGBA, not interlaced")
    raw, stride, rows, prev = zlib.decompress(idat), w * 4, [], bytearray(w * 4)
    for r in range(h):
        f, line = raw[r * (stride + 1)], bytearray(raw[r * (stride + 1) + 1:(r + 1) * (stride + 1)])
        for i in range(stride):
            a = line[i - 4] if i >= 4 else 0
            b = prev[i]
            c = prev[i - 4] if i >= 4 else 0
            if f == 1: line[i] = (line[i] + a) & 255
            elif f == 2: line[i] = (line[i] + b) & 255
            elif f == 3: line[i] = (line[i] + (a + b) // 2) & 255
            elif f == 4:
                p = a + b - c; pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(line); prev = line
    alpha = lambda x, y: rows[y][x * 4 + 3]
    edges = {"top": [alpha(x, 0) for x in range(w)], "bottom": [alpha(x, h - 1) for x in range(w)],
             "left": [alpha(0, y) for y in range(h)], "right": [alpha(w - 1, y) for y in range(h)]}
    for name, values in edges.items():
        if max(values) == 0:
            sys.exit(f"embedded PNG has a transparent border at the {name}: crop it to the artwork")

path, min_margin, min_size = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
root = ET.parse(path).getroot()
vx, vy, vw, vh = (float(v) for v in root.get("viewBox").split())

def transform(text):
    """(sx, sy, tx, ty) for a list of translate()/scale() transforms."""
    sx = sy = 1.0; tx = ty = 0.0
    for name, args in re.findall(r"(translate|scale|matrix|rotate|skewX|skewY)\(([^)]*)\)", text or ""):
        a = [float(v) for v in re.split(r"[ ,]+", args.strip())]
        if name == "translate":
            dx, dy = a[0], a[1] if len(a) > 1 else 0.0
            tx += sx * dx; ty += sy * dy
        elif name == "scale":
            sx *= a[0]; sy *= a[1] if len(a) > 1 else a[0]
        else:
            sys.exit(f"unsupported transform {name}")
    return sx, sy, tx, ty

xs, ys = [], []
def walk(el, t):
    sx, sy, tx, ty = t
    esx, esy, etx, ety = transform(el.get("transform"))
    t = (sx * esx, sy * esy, tx + sx * etx, ty + sy * ety)
    tag = el.tag.split("}")[-1]
    if tag == "path":
        d = el.get("d")
        if re.search(r"[a-z]", re.sub(r"e[-+]?\d", "", d)):
            sys.exit("relative path commands are not supported")
        nums = [float(v) for v in re.findall(r"-?\d*\.?\d+(?:e[-+]?\d+)?", d)]
        for x, y in zip(nums[0::2], nums[1::2]):
            xs.append(t[0] * x + t[2]); ys.append(t[1] * y + t[3])
    elif tag == "image":
        x, y = float(el.get("x", 0)), float(el.get("y", 0))
        w, h = float(el.get("width")), float(el.get("height"))
        for px, py in ((x, y), (x + w, y + h)):
            xs.append(t[0] * px + t[2]); ys.append(t[1] * py + t[3])
        href = el.get("{http://www.w3.org/1999/xlink}href") or el.get("href") or ""
        if href.startswith("data:image/png;base64,"):
            check_png(base64.b64decode(href.split(",", 1)[1]))
        else:
            sys.exit("only embedded PNG images are supported")
    elif tag in ("rect", "circle", "ellipse", "polygon", "polyline", "line", "use", "text"):
        sys.exit(f"unsupported element {tag}")
    for child in el:
        if child.tag.split("}")[-1] not in ("defs", "title", "style"):
            walk(child, t)

walk(root, (1.0, 1.0, 0.0, 0.0))
left, right = (min(xs) - vx) / vw, (max(xs) - vx) / vw
top, bottom = (min(ys) - vy) / vh, (max(ys) - vy) / vh
print(f"artwork box: x {left:.3f}-{right:.3f}, y {top:.3f}-{bottom:.3f} of the canvas")
margin = min(left, top, 1 - right, 1 - bottom)
size = max(right - left, bottom - top)
if margin < min_margin:
    sys.exit(f"margin {margin:.3f} is under {min_margin}")
if size < min_size:
    sys.exit(f"artwork spans {size:.3f}, under {min_size}")
