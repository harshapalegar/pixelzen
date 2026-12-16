"""Zen's email animations: one looping GIF per mood, drawn from the same pixel art as generate.py.

Email clients can't be trusted with CSS animation (Gmail strips it), but every client plays GIFs, and Outlook for
Windows shows the first frame. So every animation starts on a frame that works as a still.

    python3 docs/zen/assets/mascot/animate.py            # writes site/public/assets/email/zen-*.gif
    python3 docs/zen/assets/mascot/animate.py OUT_DIR

Output is 300×300 (shown at 150×150 in the email, so it stays sharp on Retina), on white, the hero card's colour.
"""

import math
import os
import sys

import numpy as np
from PIL import Image, ImageDraw

sys.path.insert(0, os.path.dirname(__file__))
from generate import EYE, U  # noqa: E402  (the shared face sprites and pixel size)

OUT = 300                  # output size in px
SS = 4                     # supersampling for the soft body
R = OUT * SS               # render size
K = R / 100                # px per design unit at render size
COLORS = 256               # fewer leaves rings in the soft shadow
FPS_MS = 90                # frame time
BG = (255, 255, 255)
INK = (20, 26, 51)         # #141A33, the face ink
WHITE = (255, 255, 255)
BLUSH = (255, 111, 181)    # #FF6FB5
AMBER = (255, 178, 36)
MINT = (70, 224, 160)
SKY = (143, 216, 255)
LILAC = (185, 163, 240)
PINK = (255, 134, 194)
DIM = (140, 147, 184)      # #8C93B8, the sleep Z

CIRCLES = [(50, 34, 22), (29, 47, 19), (71, 45, 20), (33, 70, 20), (65, 71, 21), (50, 56, 26)]
STOPS = [(0, (0xC9, 0xF3, 0xFF)), (.22, (0x5C, 0xCC, 0xF9)), (.5, (0x7F, 0xAE, 0xF8)), (.72, (0xC9, 0xA3, 0xF0)), (1, (0xFF, 0x72, 0xB8))]


def _ramp(t):
    t = np.clip(t, 0, 1)
    out = np.zeros(t.shape + (3,))
    for (a, ca), (b, cb) in zip(STOPS, STOPS[1:]):
        m = (t >= a) & (t <= b)
        f = ((t - a) / (b - a))[m][:, None]
        out[m] = np.array(ca) * (1 - f) + np.array(cb) * f
    return out


def body_layer():
    """The cloud: five lobes and one radial gradient, plus the glossy highlight. RGBA at render size."""
    ys, xs = np.mgrid[0:R, 0:R] / K
    inside = np.zeros((R, R), bool)
    for cx, cy, r in CIRCLES:
        inside |= (xs - cx) ** 2 + (ys - cy) ** 2 <= r * r
    rgb = _ramp(np.hypot(xs - 38, ys - 28) / 72)
    hl = np.clip(1 - np.hypot(xs - 43, ys - 24) / 13, 0, 1) * .75
    rgb = rgb * (1 - hl[..., None]) + 255 * hl[..., None]
    a = inside.astype(float) * 255
    return Image.fromarray(np.dstack([rgb, a]).astype(np.uint8))


def shadow_layer(squash=1.0):
    ys, xs = np.mgrid[0:R, 0:R] / K
    d = np.hypot((xs - 50) / (30 * squash), (ys - 94) / 3)
    a = np.clip(1 - d, 0, 1) * .45 * 255
    col = np.array([0x9A, 0x7B, 0xE8]) * (1 - d[..., None].clip(0, 1)) + np.array([0xFF, 0x7F, 0xC4]) * d[..., None].clip(0, 1)
    return Image.fromarray(np.dstack([col, a]).astype(np.uint8))


def sprite(draw, art, ox, oy, colors=None):
    colors = colors or {"W": WHITE, "D": INK, "P": BLUSH}
    for r, row in enumerate(art):
        for c, ch in enumerate(row):
            if ch in colors:
                x, y = (ox + c * U) * K, (oy + r * U) * K
                draw.rectangle([round(x), round(y), round(x + U * K) - 1, round(y + U * K) - 1], fill=colors[ch])


BLINK = ["......", "......", "......", "DDDDDD", "......", "......", "......", "......"]
MOUTH = [".DD.", "DDDD", ".DD."]
MOUTH_SHUT = ["....", "DDDD", "...."]


def face_layer(kind, blink=False, mouth=True, look=0.0):
    """The face sprite for a mood, at render size. `look` shifts both eyes sideways in design units."""
    img = Image.new("RGBA", (R, R), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    lx, rx, y = 27.6 + look, 53.2 + look, 33
    if blink and kind in ("awake", "listen", "speak", "confused", "work", "think"):
        yy = y + (5 if kind == "work" else 0)
        sprite(d, BLINK, lx, yy - 1)
        sprite(d, BLINK, rx, yy - 1)
    elif kind == "confused":
        sprite(d, EYE["listen"], lx - 1, y - 2)
        sprite(d, EYE["small"], rx + 2, y + 5)
    elif kind == "speak":
        sprite(d, EYE["awake"], lx, y - 1)
        sprite(d, EYE["awake"], rx, y - 1)
    else:
        yy = y + (5 if kind == "work" else 0) + (-1 if kind == "listen" else 0)
        sprite(d, EYE[kind], lx, yy)
        sprite(d, EYE[kind], rx, yy)
    if kind == "speak":
        sprite(d, MOUTH if mouth else MOUTH_SHUT, 43.6, 64)
    if kind == "happy":
        sprite(d, ["PPP"], 22, 54)
        sprite(d, ["PPP"], 69, 54)
    return img


BODY = None


FIT = .8  # Zen fills 80% of the frame, leaving room for hearts, Z's and the question mark.


def zen_frame(kind, dy=0.0, sx=1.0, sy=1.0, rot=0.0, **face):
    """Cloud + face, squashed/tilted around the bottom centre, on transparent. Render size."""
    global BODY
    sx, sy = sx * FIT, sy * FIT
    BODY = BODY or body_layer()
    char = Image.alpha_composite(BODY, face_layer(kind, **face))
    # Affine around the feet (50, 92) so squash keeps Zen on the ground.
    px, py = 50 * K, 92 * K
    c, s = math.cos(math.radians(rot)), math.sin(math.radians(rot))
    # Inverse map: output -> source.
    a, b = c / sx, s / sx
    d_, e = -s / sy, c / sy
    tx = px - a * px - b * (py + dy * K)
    ty = py - d_ * px - e * (py + dy * K)
    char = char.transform((R, R), Image.AFFINE, (a, b, tx, d_, e, ty), resample=Image.BICUBIC)
    return char


def finish(char, squash=1.0, extras=None):
    """Composite shadow + character on white, downsample, then draw crisp pixel extras at output size."""
    canvas = Image.new("RGBA", (R, R), BG + (255,))
    canvas = Image.alpha_composite(canvas, shadow_layer(squash * FIT))
    canvas = Image.alpha_composite(canvas, char)
    out = canvas.convert("RGB").resize((OUT, OUT), Image.LANCZOS)
    if extras:
        d = ImageDraw.Draw(out)
        for fn in extras:
            fn(d)
    return out


P = 6  # pixel size for extras at output scale


def px_shape(rows, x, y, color, p=P):
    def draw(d):
        for r, row in enumerate(rows):
            for c, ch in enumerate(row):
                if ch != ".":
                    d.rectangle([x + c * p, y + r * p, x + c * p + p - 1, y + r * p + p - 1], fill=color)
    return draw


HEART = [".X.X.", "XXXXX", "XXXXX", ".XXX.", "..X.."]
Z = ["XXXX", "..X.", ".X..", "XXXX"]
Q = [".XXX.", "X...X", "...X.", "..X..", ".....", "..X.."]
DOT = ["X"]


def breath(i, n, amt=.015):
    t = math.sin(2 * math.pi * i / n)
    return 1 - amt * t, 1 + amt * t  # sx, sy


# ---------------------------------------------------------------- the moods

def anim_happy(n=24):
    """Bounces and sends up two hearts. Used by: welcome, lost keys, renewal, upgrade."""
    frames = []
    for i in range(n):
        t = i / n
        hop = max(0, math.sin(2 * math.pi * t * 2)) * 4  # two little hops
        sx, sy = (1.04, .96) if hop < .3 and i % 12 in (0, 11) else (1, 1 + hop * .004)
        ex = []
        for k, (x0, col, delay) in enumerate([(30, BLUSH, 0), (232, AMBER, .5)]):
            u = (t + delay) % 1
            y = int(150 - u * 120)
            if u < .85:
                ex.append(px_shape(HEART, x0 + int(math.sin(u * 6) * 6), y, col, 5 if k else 6))
        frames.append(finish(zen_frame("happy", dy=-hop, sx=sx, sy=sy), extras=ex))
    return frames


def anim_confetti(n=24):
    """Happy, with pixel confetti falling. Used by: renewal."""
    rnd = np.random.default_rng(3)
    bits = [(int(rnd.integers(10, 290)), float(rnd.random()), [AMBER, MINT, PINK, SKY][k % 4], int(rnd.integers(5, 9))) for k in range(16)]
    frames = []
    for i in range(n):
        t = i / n
        hop = max(0, math.sin(2 * math.pi * t)) * 3
        ex = []
        for x, off, col, size in bits:
            u = (t + off) % 1
            y = int(-10 + u * 300)
            ex.append(px_shape(["X"], x + int(math.sin((u + off) * 9) * 8), y, col, size))
        frames.append(finish(zen_frame("happy", dy=-hop), extras=ex))
    return frames


def anim_awake(n=30):
    """Looks left, right, blinks. Used by: new Mac, updates ending."""
    frames = []
    for i in range(n):
        look = [0, 0, 0, -1.6, -1.6, -1.6, -1.6, 0, 0, 1.6, 1.6, 1.6, 1.6, 0, 0][i // 2 % 15]
        blink = i in (26, 27)
        sx, sy = breath(i, n)
        frames.append(finish(zen_frame("awake", sx=sx, sy=sy, blink=blink, look=look)))
    return frames


def anim_listen(n=24):
    """Ears up: sound bars pulse beside Zen. Used by: download code, Hey Zen."""
    frames = []
    cols = [SKY, LILAC, PINK]
    for i in range(n):
        ex = []
        for side, x0 in ((-1, 14), (1, 262)):
            for k in range(3):
                h = 8 + int(abs(math.sin((i / n) * 2 * math.pi * 2 + k * .9 + (side > 0))) * 34)
                x = x0 + (k * 10 if side > 0 else (2 - k) * 10)
                ex.append(lambda d, x=x, h=h, c=cols[k]: d.rectangle([x, 120 - h // 2, x + 5, 120 + h // 2], fill=c))
        sx, sy = breath(i, n, .02)
        frames.append(finish(zen_frame("listen", sx=sx, sy=sy, blink=i in (20, 21)), extras=ex))
    return frames


def anim_think(n=24):
    """Thought dots appear one by one. Used by: refund check-in."""
    frames = []
    for i in range(n):
        k = 3 - ((n - i) // 5) % 4 if i else 3  # starts with all three dots: Outlook only ever shows this frame
        ex = [px_shape(["XX", "XX"], 232 + j * 16, 62 - j * 16, INK, 5) for j in range(min(k, 3))]
        sx, sy = breath(i, n)
        frames.append(finish(zen_frame("think", sx=sx, sy=sy, rot=-2 * math.sin(i / n * 2 * math.pi)), extras=ex))
    return frames


def anim_work(n=16):
    """Busy: quick squash, typing keys flash under Zen. Used by: team welcome, what's new."""
    frames = []
    for i in range(n):
        tap = i % 4 < 2
        sx, sy = (1.02, .98) if tap else (1, 1)
        keys = []
        for k in range(5):
            on = (i + k * 3) % 5 == 0
            keys.append(lambda d, k=k, on=on: d.rectangle([90 + k * 24, 284, 108 + k * 24, 292], fill=AMBER if on else (220, 220, 216)))
        frames.append(finish(zen_frame("work", sx=sx, sy=sy), extras=keys))
    return frames


def anim_speak(n=16):
    """Mouth opens and shuts. Used by: day 1."""
    frames = []
    for i in range(n):
        open_ = i % 4 in (0, 1) and i < 12
        sx, sy = (1.01, .99) if open_ else (1, 1)
        frames.append(finish(zen_frame("speak", sx=sx, sy=sy, mouth=open_, blink=i == 14)))
    return frames


def anim_confused(n=24):
    """Tilts its head, a question mark blinks. Used by: every Mac in use."""
    frames = []
    for i in range(n):
        rot = 6 * math.sin(i / n * 2 * math.pi)
        ex = [px_shape(Q, 238, 26, AMBER, 6)] if (i // 4) % 2 == 0 else []
        frames.append(finish(zen_frame("confused", rot=rot), extras=ex))
    return frames


def anim_sleep(n=30):
    """Slow breathing, Z's drift up. Used by: updates ended, refund."""
    frames = []
    for i in range(n):
        sx, sy = breath(i, n, .025)
        ex = []
        for k in range(3):
            u = (i / n + k / 3) % 1
            size = 3 + int(u * 4)
            ex.append(px_shape(Z, 232 + int(u * 30), int(110 - u * 90), DIM, size))
        frames.append(finish(zen_frame("sleep", sx=sx, sy=sy), squash=sx, extras=ex))
    return frames


MOODS = {
    "happy": anim_happy, "confetti": anim_confetti, "awake": anim_awake, "listen": anim_listen,
    "think": anim_think, "work": anim_work, "speak": anim_speak, "confused": anim_confused, "sleep": anim_sleep,
}


def save_gif(frames, path):
    # One shared palette keeps the gradient steady between frames (no flicker) and the file small.
    # No dithering: dither noise changes every pixel every frame, which defeats GIF's frame-to-frame compression.
    strip = Image.new("RGB", (OUT, OUT * len(frames)))
    for i, f in enumerate(frames):
        strip.paste(f, (0, i * OUT))
    # Pin the exact background and accent colours, or the palette merges white with Zen's highlight and the
    # small amber/mint/pink bits wash out.
    pinned = [BG, INK, WHITE, BLUSH, AMBER, MINT, SKY, LILAC, PINK, DIM, (220, 220, 216)]
    raw = strip.quantize(colors=COLORS - len(pinned), method=Image.MEDIANCUT, dither=Image.NONE).getpalette()
    learned = [tuple(raw[i:i + 3]) for i in range(0, (COLORS - len(pinned)) * 3, 3)]
    # PIL's palette lookup is coarse, so a learned colour near a pinned one would steal its pixels.
    learned = [c for c in learned if min(sum((a - b) ** 2 for a, b in zip(c, p)) for p in pinned) > 300]
    pal = Image.new("P", (1, 1))
    pal.putpalette([v for c in pinned + learned for v in c])
    q = []
    for f in frames:
        idx = np.array(f.quantize(palette=pal, dither=Image.NONE))
        idx[np.all(np.array(f) == BG, axis=-1)] = 0  # the background is exactly the card's white
        img = Image.fromarray(idx.astype(np.uint8), "P")
        img.putpalette(pal.getpalette())
        q.append(img)
    q[0].save(path, save_all=True, append_images=q[1:], duration=FPS_MS, loop=0, optimize=True, disposal=1)


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.normpath(os.path.join(here, "../../../../site/public/assets/email"))
    os.makedirs(out, exist_ok=True)
    for name, fn in MOODS.items():
        frames = fn()
        path = os.path.join(out, f"zen-{name}.gif")
        save_gif(frames, path)
        frames[0].save(os.path.join(out, f"zen-{name}.png"))  # still, for clients that block GIFs
        print(f"{path}  {len(frames)} frames  {os.path.getsize(path) // 1024} KB")
