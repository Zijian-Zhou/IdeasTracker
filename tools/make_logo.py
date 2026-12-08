"""Draws the app logo and writes every platform icon.

    pip install pillow
    python tools/make_logo.py

Outputs: app/assets/logo.png (in-app), Windows .ico, Android mipmaps,
docs/logo.png. The logo is a light bulb (idea) holding a check mark (to-do)
on an indigo rounded square.
"""

import math
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
S = 2048  # drawing size; downscaled for anti-aliasing
INDIGO_TOP = (92, 107, 192)
INDIGO_BOTTOM = (40, 53, 147)
CHECK = (57, 73, 171)
AMBER = (255, 193, 7)
WHITE = (255, 255, 255)


def u(v: float) -> int:  # 1024-based design units -> pixels
    return round(v * S / 1024)


def rounded_line(d: ImageDraw.ImageDraw, pts, width, fill):
    d.line([(u(x), u(y)) for x, y in pts], fill=fill, width=u(width), joint="curve")
    r = u(width) / 2
    for x, y in (pts[0], pts[-1]):
        d.ellipse([u(x) - r, u(y) - r, u(x) + r, u(y) + r], fill=fill)


def draw(full_bleed: bool) -> Image.Image:
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    # Background: diagonal indigo gradient inside a rounded square.
    grad = Image.new("RGBA", (S, S))
    gp = grad.load()
    for y in range(S):
        for x in range(0, S, 1):
            t = (x + y) / (2 * S)
            gp[x, y] = tuple(round(a + (b - a) * t) for a, b in zip(INDIGO_TOP, INDIGO_BOTTOM)) + (255,)
    mask = Image.new("L", (S, S), 0)
    m = ImageDraw.Draw(mask)
    if full_bleed:
        m.rectangle([0, 0, S, S], fill=255)
    else:
        m.rounded_rectangle([0, 0, S - 1, S - 1], radius=u(230), fill=255)
    img.paste(grad, (0, 0), mask)

    d = ImageDraw.Draw(img)
    cx, cy, r = 512, 450, 235
    # Rays
    for ang in (-150, -115, -65, -30):
        a = math.radians(ang)
        p1 = (cx + math.cos(a) * (r + 45), cy + math.sin(a) * (r + 45))
        p2 = (cx + math.cos(a) * (r + 105), cy + math.sin(a) * (r + 105))
        rounded_line(d, [p1, p2], 44, AMBER)
    # Bulb + neck
    d.ellipse([u(cx - r), u(cy - r), u(cx + r), u(cy + r)], fill=WHITE)
    d.polygon([(u(cx - 170), u(cy + 160)), (u(cx + 170), u(cy + 160)),
               (u(cx + 112), u(cy + 285)), (u(cx - 112), u(cy + 285))], fill=WHITE)
    # Screw base
    d.rounded_rectangle([u(cx - 112), u(cy + 312), u(cx + 112), u(cy + 352)], radius=u(20), fill=WHITE)
    d.rounded_rectangle([u(cx - 80), u(cy + 376), u(cx + 80), u(cy + 414)], radius=u(19), fill=WHITE)
    # Check mark
    rounded_line(d, [(cx - 118, cy + 10), (cx - 35, cy + 92), (cx + 122, cy - 78)], 66, CHECK)
    return img


def main():
    rounded = draw(full_bleed=False)

    def sized(img, n):
        return img.resize((n, n), Image.LANCZOS)

    (ROOT / "app/assets").mkdir(exist_ok=True)
    sized(rounded, 512).save(ROOT / "app/assets/logo.png")
    sized(rounded, 256).save(ROOT / "docs/logo.png")
    sized(rounded, 256).save(ROOT / "app/windows/runner/resources/app_icon.ico",
                             sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
    for name, n in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
        sized(rounded, n).save(ROOT / f"app/android/app/src/main/res/mipmap-{name}/ic_launcher.png")
    print("icons written")


if __name__ == "__main__":
    main()
