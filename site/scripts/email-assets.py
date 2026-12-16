"""The emails' still art as PNGs (Gmail and Outlook don't show SVG): the footer's pixel band, the small icons, and Zen
for the notch header. Zen's animations come from docs/zen/assets/mascot/animate.py.

    python3 site/scripts/email-assets.py
"""

import os
import random
import re
import sys
from pathlib import Path

from PIL import Image, ImageDraw

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "site/public/assets/email"
sys.path.insert(0, str(ROOT / "docs/zen/assets/mascot"))

INK, AMBER, MINT, PINK, SKY, LILAC = "#111111", "#FFB224", "#46E0A0", "#FF6FB5", "#8FD8FF", "#B9A3F0"

# name: (size in art pixels, [(svg path made of h/v runs, colour)]), copied from the Paper boards.
ICONS = {
    "lock": ((10, 12), [("M3 0h4v1H3zM2 1h1v4H2zM7 1h1v4H7zM0 5h10v7H0z", INK), ("M4 7h2v3H4z", AMBER)]),
    "hourglass": ((10, 12), [("M0 0h10v1H0zM0 11h10v1H0zM1 1h1v3H1zM8 1h1v3H8zM2 4h1v1H2zM7 4h1v1H7zM3 5h1v2H3zM6 5h1v2H6zM2 7h1v1H2zM7 7h1v1H7zM1 8h1v3H1zM8 8h1v3H8z", INK), ("M2 2h6v2H2zM4 6h2v1H4zM3 9h4v2H3z", AMBER)]),
    "chat": ((12, 11), [("M1 0h10v1H1zM0 1h1v6H0zM11 1h1v6H11zM1 7h4v1H1zM7 7h4v1H7zM3 8h2v2H3zM5 7h1v1H5z", INK), ("M3 3h1v2H3zM6 3h1v2H6zM8 3h1v2H8z", PINK)]),
    "mac": ((13, 10), [("M1 0h11v1H1zM1 1h1v6H1zM11 1h1v6h-1zM1 7h11v1H1zM0 8h13v2H0z", INK), ("M2 1h9v6H2z", SKY), ("M5 9h3v1H5z", AMBER)]),
    "warn": ((11, 10), [("M5 0h1v1H5zM4 1h3v2H4zM3 3h5v2H3zM2 5h7v2H2zM1 7h9v1H1zM0 8h11v2H0z", "#FF5A3C"), ("M5 3h1v3H5zM5 7h1v1H5z", "#FFFFFF")]),
    "heart": ((7, 6), [("M1 0h2v1H1zM4 0h2v1H4zM0 1h7v2H0zM1 3h5v1H1zM2 4h3v1H2zM3 5h1v1H3z", PINK)]),
}


def icon(name, scale=6):
    (w, h), paths = ICONS[name]
    img = Image.new("RGB", (w * scale, h * scale), "#FFFFFF")
    d = ImageDraw.Draw(img)
    for path, colour in paths:
        # Every subpath is an axis-aligned rectangle: M x y, then h/v runs. Its first point and size are enough.
        for x, y, hx, vy in re.findall(r"M(\d+) (\d+)h(\d+)v(\d+)", path):
            x, y, hx, vy = int(x), int(y), int(hx), int(vy)
            d.rectangle([x * scale, y * scale, (x + hx) * scale - 1, (y + vy) * scale - 1], fill=colour)
    img.save(OUT / f"icon-{name}.png", optimize=True)


def band(cols=75, rows=6, px=16):
    """Desk dissolving into the footer's paper, 600x48 shown, drawn at 2x."""
    rnd = random.Random(7)
    img = Image.new("RGB", (cols * px, rows * px), "#ECECEA")
    d = ImageDraw.Draw(img)
    for r in range(rows):
        for c in range(cols):
            if rnd.random() < ((r + 1) / rows) ** 1.4:
                colour = "#F4F4F1"
                if r < rows - 1 and rnd.random() < .10:
                    colour = rnd.choice([AMBER, MINT, PINK, SKY, LILAC, "#000000"])
                d.rectangle([c * px, r * px, (c + 1) * px - 1, (r + 1) * px - 1], fill=colour)
    img.save(OUT / "pixel-band.png", optimize=True)


def brand():
    """Zen's resting face on the notch's black, 36x36 shown, drawn at 3x."""
    import animate
    char = animate.zen_frame("happy")
    img = Image.alpha_composite(Image.new("RGBA", char.size, (0, 0, 0, 255)), char)
    box = [round(v * animate.K) for v in (12, 18, 88, 94)]
    img.crop(box).resize((108, 108), Image.LANCZOS).convert("RGB").save(OUT / "brand.png", optimize=True)


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    for name in ICONS:
        icon(name)
    band()
    brand()
    print("\n".join(sorted(f"{f.name} {os.path.getsize(f) // 1024} KB" for f in OUT.iterdir() if not f.name.startswith("zen-"))))
