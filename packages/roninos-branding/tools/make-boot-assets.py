# Renders the images of the RoninOS Plymouth theme (roninos/) from the 3D logo and, with
# --preview, a 1920x1080 MP4 that follows the same timeline as roninos.script.
#
# Animation (logo only, black screen):
#   0.00-0.25 s  black
#   0.25-1.25 s  the two pieces of the logo slide toward each other along the
#                logo's own diagonal and lock together, fading in
#   then (loop)  a point of light runs around the silhouette of each piece,
#                trailing a red tail, and a soft red glow breathes behind
import re, math, sys, os, subprocess
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "roninos")
# the 3D logo, transparent (Logos/make-logos-3d.py)
SRC = os.path.expanduser("~/Documents/RoninOS/Logos/RoninOS-Logo-3D.png")

LOGO = 480            # logo width inside the canvas, px
PAD = 30
CANVAS = LOGO + 2 * PAD
GLOW = 2 * CANVAS     # glow canvas (centred on the logo)
EDGE_FRAMES = 60      # one lap of the silhouette light
LAP = 2.4             # seconds per lap

def save_rgba(rgb, a, path):
    arr = np.dstack([np.clip(rgb, 0, 1), np.clip(a, 0, 1)])
    Image.fromarray((arr * 255 + 0.5).astype(np.uint8), "RGBA").save(path, optimize=True)

def place(im, size, width):
    """The logo scaled to `width`, centred on a transparent size x size canvas."""
    h = round(im.height * width / im.width)
    small = im.resize((width, h), Image.LANCZOS)
    c = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    c.alpha_composite(small, ((size - width) // 2, (size - h) // 2))
    a = np.asarray(c, np.float32) / 255
    return a[..., :3], a[..., 3]

def cut_line(alpha):
    """The diagonal gap between the lower-left piece and the rest of the R:
    returns (point on the gap, unit direction pointing down-right, top row of
    the lower-left piece)."""
    solid = alpha > 0.5
    cols = np.nonzero(solid.any(0))[0]
    x_in = cols[0] + 6                          # a column just inside the left edge
    rows = np.nonzero(solid[:, x_in])[0]
    breaks = np.nonzero(np.diff(rows) > 1)[0]   # top bar | slot | lower-left piece
    tri_top = rows[breaks[0] + 1]
    pts = []
    for y in range(tri_top + 4, rows[-1] - 4):
        r = solid[y]
        xs = np.nonzero(r)[0]
        runs = np.split(xs, np.nonzero(np.diff(xs) > 1)[0] + 1)
        if len(runs) >= 2:
            pts.append(((runs[0][-1] + runs[1][0]) / 2, y))
    pts = np.array(pts, np.float64)
    c = pts.mean(0)
    _, _, vt = np.linalg.svd(pts - c)
    d = vt[0] if vt[0][1] > 0 else -vt[0]
    return c, d / np.linalg.norm(d), tri_top

def split(rgb, alpha):
    c, d, tri_top = cut_line(alpha)
    h, w = alpha.shape
    yy, xx = np.mgrid[0:h, 0:w]
    side = (xx - c[0]) * d[1] - (yy - c[1]) * d[0]   # < 0: left of the gap
    low_left = ((side < 0) & (yy >= tri_top - 3)).astype(np.float32)
    return alpha * (1 - low_left), alpha * low_left, d

def trace(b):
    """Outline of a solid shape (Moore neighbour tracing), as (x, y) points."""
    ys, xs = np.nonzero(b)
    y0 = ys.min(); x0 = xs[ys == y0].min()
    nb = [(0, -1), (-1, -1), (-1, 0), (-1, 1), (0, 1), (1, 1), (1, 0), (1, -1)]
    cur, back = (y0, x0), 0                       # came from the west
    out = [cur]
    for _ in range(200000):
        for k in range(8):
            i = (back + 1 + k) % 8
            ny, nx = cur[0] + nb[i][0], cur[1] + nb[i][1]
            if 0 <= ny < b.shape[0] and 0 <= nx < b.shape[1] and b[ny, nx]:
                back = (i + 4) % 8                # direction we came from, seen from the new pixel
                back = (back + 1) % 8
                cur = (ny, nx)
                break
        if cur == out[0] and len(out) > 2:
            break
        out.append(cur)
    p = np.array([(x, y) for y, x in out], np.float64)
    k = 7                                          # smooth the pixel staircase
    pp = np.vstack([p[-k:], p, p[:k]])
    ker = np.ones(2 * k + 1) / (2 * k + 1)
    return np.stack([np.convolve(pp[:, 0], ker, "valid"), np.convolve(pp[:, 1], ker, "valid")], 1)

def contour_coords(pts, m_piece):
    """For the pixels of a thin band on this piece's outline, return
    (ys, xs, s, dist): s is the position along the outline, 0..1."""
    dense = [pts[0]]
    for a, b in zip(pts, np.vstack([pts[1:], pts[:1]])):
        n = max(1, int(np.linalg.norm(b - a) / 0.5))
        for j in range(1, n + 1):
            dense.append(a + (b - a) * j / n)
    dense = np.array(dense)
    seg = np.linalg.norm(np.diff(dense, axis=0), axis=1)
    arc = np.concatenate([[0], np.cumsum(seg)])
    arc /= arc[-1]
    im = Image.fromarray((m_piece * 255).astype(np.uint8))
    band = (np.asarray(im.filter(ImageFilter.MaxFilter(17)), np.float32)
            - np.asarray(im.filter(ImageFilter.MinFilter(9)), np.float32)) / 255
    ys, xs = np.nonzero(band > 0.02)
    s = np.empty(len(ys), np.float64)
    dist = np.empty(len(ys), np.float64)
    P = np.stack([xs, ys], 1).astype(np.float64)
    for i0 in range(0, len(P), 2048):
        d2 = ((P[i0:i0 + 2048, None, :] - dense[None, ::2, :]) ** 2).sum(-1)
        j = d2.argmin(1)
        s[i0:i0 + 2048] = arc[::2][j]
        dist[i0:i0 + 2048] = np.sqrt(d2[np.arange(len(j)), j])
    return ys, xs, s, dist

def edge_frames(masks):
    """Overlay frames: a comet of light running around each piece's outline."""
    data = [contour_coords(trace(m > 0.5), m) for m in masks]
    TAIL = 0.30            # tail length, fraction of the lap
    HEAD = 0.012
    for f in range(EDGE_FRAMES):
        light = np.zeros((CANVAS, CANVAS), np.float32)   # intensity
        hot = np.zeros((CANVAS, CANVAS), np.float32)     # white-hot head
        for n, (ys, xs, s, dist) in enumerate(data):
            head = (f / EDGE_FRAMES + n * 0.5) % 1.0      # pieces run half a lap apart
            behind = (head - s) % 1.0                     # 0 at the head, grows along the tail
            ahead = (s - head) % 1.0
            tail = np.exp(-behind / (TAIL / 2.2)) * (behind < TAIL * 1.6)
            front = np.exp(-(ahead / HEAD) ** 2)
            prof = np.exp(-(dist / 3.2) ** 2)              # line on the outline
            v = np.maximum(tail, front) * prof
            np.maximum.at(light, (ys, xs), v.astype(np.float32))
            hv = (np.exp(-(behind / 0.035) ** 2) + front) * np.exp(-(dist / 4.5) ** 2)
            np.maximum.at(hot, (ys, xs), np.clip(hv, 0, 1).astype(np.float32))
        lim = Image.fromarray((np.clip(light, 0, 1) * 255).astype(np.uint8))
        halo = np.asarray(lim.filter(ImageFilter.GaussianBlur(9)), np.float32) / 255
        himg = Image.fromarray((np.clip(hot, 0, 1) * 255).astype(np.uint8))
        hhalo = np.asarray(himg.filter(ImageFilter.GaussianBlur(16)), np.float32) / 255
        # premultiplied composition of: red halo, orange line, white head
        red = np.array([1.0, 0.30, 0.25], np.float32)
        orange = np.array([1.0, 0.72, 0.62], np.float32)
        white = np.array([1.0, 0.95, 0.92], np.float32)
        comps = [(red, np.clip(halo * 2.6, 0, 1) * 0.75), (orange, np.clip(hhalo * 3.2, 0, 1) * 0.85),
                 (orange, np.clip(light * 1.3, 0, 1)), (white, hot)]
        rgb = np.zeros((CANVAS, CANVAS, 3), np.float32)
        a = np.zeros((CANVAS, CANVAS), np.float32)
        for c, al in comps:                               # "over" operator, back to front
            rgb = c * al[..., None] + rgb * (1 - al[..., None])
            a = al + a * (1 - al)
        rgb = np.where(a[..., None] > 1e-4, rgb / np.maximum(a[..., None], 1e-4), 0)
        save_rgba(rgb, a, os.path.join(OUT, f"edge-{f}.png"))

DIR = None

def build():
    global DIR
    os.makedirs(OUT, exist_ok=True)
    for old in os.listdir(OUT):
        if old.endswith(".png"):
            os.remove(os.path.join(OUT, old))
    src = Image.open(SRC).convert("RGBA")
    rgb, alpha = place(src, CANVAS, LOGO)
    m1, m2, DIR = split(rgb, alpha)
    save_rgba(rgb, m1, os.path.join(OUT, "piece-1.png"))
    save_rgba(rgb, m2, os.path.join(OUT, "piece-2.png"))
    save_rgba(rgb, alpha, os.path.join(OUT, "logo.png"))
    edge_frames([m1, m2])
    _, ga = place(src, GLOW, LOGO)
    im = Image.fromarray((ga * 255).astype(np.uint8))
    g = np.asarray(im.filter(ImageFilter.GaussianBlur(LOGO * 0.11)), np.float32) / 255
    g2 = np.asarray(im.filter(ImageFilter.GaussianBlur(LOGO * 0.30)), np.float32) / 255
    a = np.clip(g * 0.55 + g2 * 0.75, 0, 1)
    # fade out before the edges of the glow image, so it never shows a square
    yy, xx = np.mgrid[0:GLOW, 0:GLOW]
    r = np.hypot(xx - GLOW / 2, yy - GLOW / 2) / (GLOW / 2)
    a = a * np.clip((1.0 - r) / 0.45, 0, 1) ** 1.5
    grgb = np.zeros(a.shape + (3,), np.float32) + np.array([0.90, 0.07, 0.10], np.float32)
    save_rgba(grgb, a, os.path.join(OUT, "glow.png"))
    print("assets in", OUT, "cut direction DIRX=%.4f DIRY=%.4f" % (DIR[0], DIR[1]))

# ---------------- preview: same maths as roninos.script ----------------
FPS = 50
INTRO_START, INTRO_LEN = 0.25, 1.0

def ease_out(x):
    x = min(max(x, 0.0), 1.0)
    return 1 - (1 - x) ** 3

def state(frame):
    """Mirrors roninos.script."""
    t = frame / FPS
    s = {"slide": 1 - ease_out((t - INTRO_START) / INTRO_LEN),
         "alpha": min(max((t - INTRO_START) / 0.6, 0), 1)}
    locked_at = INTRO_START + INTRO_LEN
    if t < locked_at:
        s.update(locked=False, glow=0.0, edge=-1, edge_alpha=0.0)
        return s
    lt = t - locked_at
    s["locked"] = True
    s["glow"] = min(lt / 0.8, 1) * (0.55 + 0.15 * math.sin(lt * 2 * math.pi / 3.0))
    s["edge"] = int(lt / LAP * EDGE_FRAMES) % EDGE_FRAMES
    s["edge_alpha"] = min(lt / 0.4, 1)
    return s

def preview(seconds=8, W=1920, H=1080, path=None):
    path = path or os.path.join(HERE, "roninos-boot-preview.mp4")
    load = lambda n: Image.open(os.path.join(OUT, n)).convert("RGBA")
    p1, p2, logo, glow = load("piece-1.png"), load("piece-2.png"), load("logo.png"), load("glow.png")
    edges = [load(f"edge-{i}.png") for i in range(EDGE_FRAMES)]
    f = (H * 0.17) / LOGO          # same scaling rule as the script
    sc = lambda im: im.resize((max(1, round(im.width * f)), max(1, round(im.height * f))), Image.BILINEAR)
    p1, p2, logo, glow = sc(p1), sc(p2), sc(logo), sc(glow)
    edges = [sc(e) for e in edges]
    cw = logo.width
    x0, y0 = (W - cw) // 2, int(H * 0.46 - cw / 2)
    gx, gy = (W - glow.width) // 2, y0 + (cw - glow.height) // 2
    D = LOGO * 0.20 * f
    proc = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24",
                             "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-", "-c:v", "libx264", "-pix_fmt",
                             "yuv420p", "-crf", "16", "-preset", "slow", path], stdin=subprocess.PIPE)
    def with_alpha(im, a):
        if a >= 1:
            return im
        r, g, b, al = im.split()
        return Image.merge("RGBA", (r, g, b, al.point(lambda v: int(v * a))))
    for fr in range(int(seconds * FPS)):
        s = state(fr)
        frame = Image.new("RGBA", (W, H), (0, 0, 0, 255))
        if s["glow"] > 0:
            frame.alpha_composite(with_alpha(glow, s["glow"]), (gx, gy))
        if not s["locked"]:
            off = s["slide"] * D
            frame.alpha_composite(with_alpha(p1, s["alpha"]), (round(x0 - DIR[0] * off), round(y0 - DIR[1] * off)))
            frame.alpha_composite(with_alpha(p2, s["alpha"]), (round(x0 + DIR[0] * off), round(y0 + DIR[1] * off)))
        else:
            frame.alpha_composite(logo, (x0, y0))
            frame.alpha_composite(with_alpha(edges[s["edge"]], s["edge_alpha"]), (x0, y0))
        proc.stdin.write(frame.convert("RGB").tobytes())
    proc.stdin.close()
    proc.wait()
    print("preview", path)

if __name__ == "__main__":
    build()
    if "--preview" in sys.argv:
        preview()
