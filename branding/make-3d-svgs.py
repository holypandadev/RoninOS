# Writes the RoninOS logo SVGs with the 3D logo embedded as a PNG, so every place
# that takes the logo by its SVG name (pixmaps, /usr/share/roninos/logos) shows
# the 3D one. The flat vector logos stay as *-flat.svg.
#
#   python3 branding/make-3d-svgs.py        (from the repo root)
import base64, io
from PIL import Image

def embed(png, px_w, square, dst):
    im = Image.open(png).convert("RGBA")
    h = round(im.height * px_w / im.width)
    im = im.resize((px_w, h), Image.LANCZOS)
    if square:                                   # icons: logo centred on a square
        c = Image.new("RGBA", (px_w, px_w), (0, 0, 0, 0))
        c.alpha_composite(im, (0, (px_w - h) // 2))
        im = c
    buf = io.BytesIO()
    im.save(buf, "PNG", optimize=True)
    w, h = im.size
    data = base64.b64encode(buf.getvalue()).decode()
    with open(dst, "w") as f:
        f.write(f'<?xml version="1.0" encoding="UTF-8"?>\n'
                f'<!-- RoninOS 3D logo (from {png}), made by branding/make-3d-svgs.py. -->\n'
                f'<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" '
                f'width="{w}" height="{h}" viewBox="0 0 {w} {h}">\n'
                f'  <image width="{w}" height="{h}" xlink:href="data:image/png;base64,{data}"/>\n</svg>\n')
    print(dst, im.size)

R, T = "branding/logos/roninos-logo-3d.png", "branding/logos/roninos-textlogo-3d.png"
for d in ("branding/logos", "packages/roninos-branding/files/logos"):
    embed(R, 512, True, f"{d}/roninos-logo.svg")
    embed(T, 1200, False, f"{d}/roninos-textlogo.svg")
