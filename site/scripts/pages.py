"""Builds every page of pixelzen.app: one menu bar (with Zen in its notch), one download popup and one footer around
each page's body. The design is docs/zen/SITE-V3-PLAN.md. Run: python3 site/scripts/pages.py."""
import json
from datetime import date
from html import escape
from pathlib import Path

PUBLIC = Path(__file__).resolve().parent.parent / "public"
CHANGELOG = Path(__file__).resolve().parent.parent / "changelog.json"

GITHUB = "https://github.com/harshapalegar/pixelzen"

NAV = [("features", "/#features", "features"), ("github", "/github/", "github"), ("changelog", "/changelog/", "changelog"),
       ("roadmap", "/roadmap/", "roadmap"), ("support", "/support/", "support")]


def px_path(rows, ch="#", size=1, x0=0, y0=0):
    """SVG path data for the cells of ASCII art `rows` that hold `ch`: one rectangle per run of cells in a row."""
    d = []
    for y, row in enumerate(rows):
        x = 0
        while x < len(row):
            if row[x] != ch:
                x += 1
                continue
            start = x
            while x < len(row) and row[x] == ch:
                x += 1
            w = (x - start) * size
            d.append(f"M{x0 + start * size} {y0 + y * size}h{w}v{size}h-{w}z")
    return "".join(d)


# Things lying around on the desktop: ASCII pixel art, one character per colour.
ART_COLORS = {"#": "#16181F", "b": "#62BEEA", "B": "#8ED9FA", "c": "#B4E8FF", "g": "#C9CCD2", "G": "#A6AAB3", "l": "#E6E8EC",
              "w": "#FFFFFF", "r": "#FF5A3C", "p": "#FF76BA", "P": "#FFB3D8", "y": "#FFC24A", "m": "#46E0A0", "v": "#B9A3F0",
              "n": "#8A5A3A", "s": "#5CCCF9"}
ART = {
    "folder": ["..bbbbbb..........", ".bbbbbbbb.........", ".bbbbbbbbbbbbbbb..", ".bbbbbbbbbbbbbbbb.", ".cccccccccccccccc.",
               ".BBBBBBBBBBBBBBBB.", ".BBBBBBBBBBBBBBBB.", ".BBBBBBBBBBBBBBBB.", ".BBBBBBBBBBBBBBBB.", ".BBBBBBBBBBBBBBBB.",
               ".BBBBBBBBBBBBBBBB.", ".BBBBBBBBBBBBBBBB.", "..bbbbbbbbbbbbbb.."],
    "trash": ["....yy...pp...", "..ssyyy.ppprr.", "..ssswwwwprrr.", "GGGGGGGGGGGGGG", "GllllllllllllG", ".GlgGlgGlgGlG.",
              ".GlgGlgGlgGlG.", ".GlgGlgGlgGlG.", ".GlgGlgGlgGlG.", "..GgGlgGlgGG..", "..GgGlgGlgGG..", "..GgGlgGlgGG..",
              "..GGGGGGGGGG.."],
    "floppy": ["##############", "#ssgggggggsss#", "#ssgggg##gsss#", "#ssgggg##gsss#", "#ssgggggggsss#", "#ssssssssssss#",
               "#ssssssssssss#", "#swwwwwwwwwws#", "#sw########ws#", "#swwwwwwwwwws#", "#sw#####wwwws#", "#swwwwwwwwwws#",
               "##############"],
    "heart": [".ppp...ppp.", "pPPpp.ppppp", "pPPpppppppp", "pPppppppppp", "ppppppppppp", ".ppppppppp.", "..ppppppp..", "...ppppp...",
              "....ppp....", ".....p....."],
    "cup": ["..g...g....", "...g...g...", "..g...g....", "...........", "wwwwwwwww..", "wnnnnnnnwgg", "wwwwwwwww.g", "wwwwwwwww.g",
            "wwwwwwwwwgg", "wwwwwwwww..", ".lllllll...", "..lllll...."],
    "ball": ["....rrrr....", "..rrrrrryy..", ".pprrrryyyy.", ".pppprryyyy.", "pppppppyymmm", "vvppppwwmmmm", "vvvvvwwsmmmm",
             "vvvvvvssssmm", ".vvvvssssss.", ".vvvsssssss.", "..vvssssss..", "....ssss...."],
    "chute": ["......ssssssssss......", "...ssssssccccsspppp...", "..ssssswwwwwwppppppp..", ".ssssswwwwwwwwpppppp..",
              "ssssswwwwwwwwwwppppppp", "ssssswwwwwwwwwwppppppp", "ss.sswww.ww.wwwpp.pppp", "#....#...##...#....#.#",
              ".#....#..##..#....#...", "..#....#.##.#....#....", "...#...#.##.#...#.....", "....#...#..#...#......", ".....#..#..#..#......."],
    "arrow": ["#..........", "##.........", "#s#........", "#ss#.......", "#sss#......", "#svvv#.....", "#vvvvv#....", "#vvvppp#...",
              "#ppppppp#..", "#ppp#####..", "#p##p#.....", "##.#pp#....", "....#p#....", ".....#....."],
    "moon": ["..###...", ".###....", "###.....", "###.....", "###....#", "####..##", ".######.", "..####.."],
    "sun": ["...##...", ".#....#.", "...##...", "#.####.#", "#.####.#", "...##...", ".#....#.", "...##..."],
    "wifi": ["..#####..", ".#.....#.", "#..###..#", "..#...#..", "....#....", "...###...", "....#...."],
    "battery": ["############.", "#..........#.", "#.#######..##", "#.#######..##", "#.#######..##", "#..........#.", "############."],
}


def art(name, px=3, cls="", color=None):
    """A sprite as an inline SVG, px CSS pixels per cell. color: draw every '#' cell in this colour instead."""
    rows = ART[name]
    w = max(len(r) for r in rows)
    paths = "".join(f'<path fill="{color if color and ch == "#" else fill}" d="{px_path(rows, ch)}"/>'
                    for ch, fill in ART_COLORS.items() if any(ch in r for r in rows))
    return (f'<svg class="px {cls}" viewBox="0 0 {w} {len(rows)}" width="{w * px}" height="{len(rows) * px}" '
            f'shape-rendering="crispEdges" aria-hidden="true">{paths}</svg>')


GH_MARK = ('<svg class="gh" viewBox="0 0 16 16" width="18" height="18" fill="currentColor" aria-hidden="true"><path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 '
           '5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 '
           '1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 '
           '0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27s1.36.09 2 .27c1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 '
           '3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8"/></svg>')


def win(title, body, cls="", tag="div", attrs=""):
    """A desktop window: three pixel lights, a title and whatever goes inside."""
    return (f'<{tag} class="win {cls}"{attrs}><div class="win-bar"><span class="lights" aria-hidden="true"><i></i><i></i><i></i></span>'
            f'<span class="win-title">{title}</span></div><div class="win-in">{body}</div></{tag}>')


def clip(name, label=None, cls=""):
    """A silent looping clip from public/film, played by app.js only while it's on screen."""
    a11y = f'role="img" aria-label="{escape(label)}"' if label else 'aria-hidden="true"'
    return (f'<video class="clip {cls}" data-clip muted loop playsinline preload="none" poster="/film/{name}.jpg" {a11y}>'
            f'<source src="/film/{name}.mp4" type="video/mp4"></video>')


# 8×8 pixel icons, drawn on a grid so they stay crisp at any size.
ICONS = {
    "bolt": '<path d="M4 0h2v1H4zM3 1h2v1H3zM2 2h2v1H2zM1 3h5v1H1zM3 4h2v1H3zM2 5h2v1H2zM1 6h2v1H1zM0 7h2v1H0z"/>',
    "check": '<path d="M0 0h8v1H0zM0 7h8v1H0zM0 1h1v6H0zM7 1h1v6H7zM5 2h1v1H5zM4 3h1v1H4zM2 3h1v1H2zM3 4h1v1H3z"/>',
    "layers": '<path d="M2 0h6v1H2zM7 1h1v4H7zM1 2h6v1H1zM6 3h1v3H6zM0 4h6v4H0z"/>',
    "speaker": '<path d="M0 3h2v2H0zM2 2h1v4H2zM3 1h1v6H3zM5 2h1v1H5zM5 5h1v1H5zM6 3h1v2H6zM7 1h1v1H7zM7 6h1v1H7z"/>',
    "plug": '<path d="M2 0h1v2H2zM5 0h1v2H5zM1 2h6v3H1zM2 5h4v1H2zM3 6h2v2H3z"/>',
    "lock": '<path d="M2 0h4v1H2zM1 1h1v3H1zM6 1h1v3H6zM0 4h8v4H0z"/><path d="M3 5h2v2H3z" fill="#46E0A0"/>',
    "mac": '<path d="M1 1h6v1H1zM1 2h1v3H1zM6 2h1v3H6zM1 5h6v1H1zM0 6h8v1H0z"/>',
    "key": '<path d="M0 2h3v1H0zM0 3h1v2H0zM2 3h1v2H2zM0 5h3v1H0zM3 3h5v1H3zM6 4h1v2H6zM4 4h1v1H4z"/>',
    "arrows": '<path d="M5 0h1v1H5zM0 1h7v1H0zM5 2h1v1H5zM2 5h1v1H2zM1 6h7v1H1zM2 7h1v1H2z"/>',
    "heart": '<path d="M1 1h2v1H1zM5 1h2v1H5zM0 2h8v2H0zM1 4h6v1H1zM2 5h4v1H2zM3 6h2v1H3z"/>',
    "chat": '<path d="M0 0h8v5H0zM1 5h2v1H1zM1 6h1v1H1z"/><path d="M2 2h1v1H2zM4 2h1v1H4zM6 2h1v1H6z" fill="#fff"/>',
    "refresh": '<path d="M2 0h4v1H2zM1 1h1v1H1zM6 1h1v1H6zM0 2h1v4H0zM7 2h1v1H7zM6 3h2v1H6zM1 6h1v1H1zM6 5h1v2H6zM2 7h4v1H2z"/>',
    "wrench": '<path d="M5 0h3v1H5zM4 1h2v1H4zM7 1h1v2H7zM4 2h1v2H4zM6 3h2v1H6zM3 4h2v1H3zM2 5h2v1H2zM1 6h2v1H1zM0 7h2v1H0z"/>',
    "mail": '<path d="M0 1h8v6H0z"/><path d="M1 2h1v1H1zM2 3h1v1H2zM3 4h2v1H3zM5 3h1v1H5zM6 2h1v1H6z" fill="#fff"/>',
    "download": '<path d="M3 0h2v4H3zM1 3h1v1H1zM6 3h1v1H6zM2 4h1v1H2zM5 4h1v1H5zM3 5h2v1H3zM0 6h1v2H0zM7 6h1v2H7zM0 7h8v1H0z"/>',
    "code": '<path d="M2 1h1v1H2zM1 2h1v1H1zM0 3h1v2H0zM1 5h1v1H1zM2 6h1v1H2zM5 1h1v1H5zM6 2h1v1H6zM7 3h1v2H7zM6 5h1v1H6zM5 6h1v1H5zM4 2h1v1H4zM3 5h1v1H3z"/>',
    "eye": '<path d="M2 1h4v1H2zM1 2h1v1H1zM6 2h1v1H6zM0 3h1v2H0zM7 3h1v2H7zM3 3h2v2H3zM1 5h1v1H1zM6 5h1v1H6zM2 6h4v1H2z"/>',
}


def icon(name, color="#000"):
    return f'<svg class="pixel-icon" viewBox="0 0 8 8" fill="{color}" aria-hidden="true">{ICONS[name]}</svg>'


SITE = "https://pixelzen.app"
OG_IMAGE = SITE + "/og.png"


def social(title, desc, url):
    """Open Graph and X card tags, so a shared link shows Zen's card with the page's own title."""
    title, desc = escape(title), escape(desc)
    return f"""<meta property="og:type" content="website">
  <meta property="og:site_name" content="PixelZen">
  <meta property="og:url" content="{url}">
  <meta property="og:title" content="{title}">
  <meta property="og:description" content="{desc}">
  <meta property="og:image" content="{OG_IMAGE}">
  <meta property="og:image:width" content="1200">
  <meta property="og:image:height" content="630">
  <meta property="og:image:alt" content="Zen, a small blue cloud, next to the words: Hold Option. Zen does the rest.">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:title" content="{title}">
  <meta name="twitter:description" content="{desc}">
  <meta name="twitter:image" content="{OG_IMAGE}">
  """


# Visit counts for public pages, from our own analytics.pixelzen.app (see analytics/README.md and /privacy/#website).
# Order, account and error pages (noindex) never load it.
# Served first-party through functions/zen, so blocklists aimed at analytics.* hosts don't hide visitors.
ANALYTICS = '  <script defer data-website-id="pixelzen-web" data-api="/zen/p" src="/zen/z.js"></script>\n'


def head(title, desc, robots="", extra_head="", canonical=None, og_desc=None, track=True):
    canon = (f'<link rel="canonical" href="{SITE}{canonical}">\n  ' + social(title, og_desc or desc, SITE + canonical)
             if canonical else "")
    return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{title}</title>
  <meta name="description" content="{desc}">
  {canon}{robots}<meta name="theme-color" content="#F5F5F3">
  <link rel="icon" type="image/png" sizes="32x32" href="/assets/icon/zen-32.png">
  <link rel="icon" type="image/png" sizes="64x64" href="/favicon.png">
  <link rel="apple-touch-icon" href="/apple-touch-icon.png">
  <link rel="manifest" href="/site.webmanifest">
  <link rel="preload" href="/fonts/VT323-Regular.ttf" as="font" type="font/ttf" crossorigin>
  <link rel="stylesheet" href="/styles.css">
  <script>try{{if(localStorage.getItem("pz-night")==="1")document.documentElement.dataset.night=""}}catch{{}}</script>
  <script src="/zen.js" defer></script>
  <script src="/app.js" defer></script>
  <script src="/footer.js" defer></script>
{ANALYTICS if track else ""}{extra_head}</head>
"""


def body_open(current="", body_attrs=""):
    cur = ' aria-current="page"'
    links = "".join(f'<a href="{href}"{cur if key == current else ""}>{label}</a>' for label, href, key in NAV)
    # Sign in, or (app.js, when the pz_in cookie says so) Account: the site's own account page.
    signin = f'<a class="nav-signin" href="/signin/" data-signin{cur if current in ("signin", "account") else ""}>sign in</a>'
    return f"""<body{body_attrs}>
<a class="skip-link" href="#content">Skip to content</a>
<header class="menubar">
  <nav class="bar-left" aria-label="Main">
    <a class="brand" href="/">pixelzen</a>
    <div class="nav-links" id="nav-links">{links}{signin}</div>
  </nav>
  <button class="notch" type="button" id="notch" aria-label="Zen. Hold Option, or press here, to ask for something">
    <span class="notch-top"><span class="notch-zen" data-notch-zen></span><span class="notch-right" data-notch-right></span></span>
    <span class="notch-body" data-notch-body></span>
  </button>
  <p class="sr" role="status" data-notch-live></p>
  <div class="bar-right">
    <button class="lamp" type="button" data-lamp aria-label="Turn the lights off" aria-pressed="false">{art("moon", 2, "moon", "currentColor")}{art("sun", 2, "sun", "currentColor")}</button>
    <span class="bar-icons" aria-hidden="true">{art("wifi", 2, "", "currentColor")}{art("battery", 2, "", "currentColor")}</span>
    <time class="clock" data-clock aria-hidden="true"></time>
    <a class="bar-get" href="/download" data-download>get pixelzen</a>
    <button class="nav-menu" type="button" aria-label="Menu" aria-expanded="false" aria-controls="nav-links"><span></span></button>
  </div>
</header>
"""


DL = icon("download", "currentColor")

# The popup every "get" button opens (id "hire" for app.js): how to start, and the download. A download started anywhere on the page opens it as "Your download has started" with the same steps.
HIRE = f"""<dialog class="hire" id="hire" aria-labelledby="hire-title">
  <div class="win-bar"><form method="dialog"><button class="hire-close" aria-label="Close"></button></form><span class="win-title">get zen</span></div>
  <div class="hire-in">
    <div class="hire-head">
      <img class="hire-zen" src="/assets/zen-happy.svg" alt="" width="96" height="96">
      <div>
        <p class="eyebrow" data-try-eyebrow>FREE AND OPEN SOURCE</p>
        <h2 id="hire-title" data-try-title>zen is free, for good.</h2>
        <p class="hire-note" data-hire-note hidden></p>
        <p data-try-sub>Download PixelZen and sign in with Google or your email. Every feature works on every Mac you sign in on, up to 10.</p>
      </div>
    </div>
    <ol class="try-steps">
      <li><span class="n">1</span><b>Download</b><span>Drag PixelZen into Applications and open it.</span></li>
      <li><span class="n">2</span><b>Sign in</b><span>With Google or your email. One account for all your Macs.</span></li>
      <li><span class="n">3</span><b>Hold ⌥, say hi</b><span>Zen uses the Claude or ChatGPT plan you already have.</span></li>
    </ol>
    <div class="try-cta">
      <a class="btn btn-blue" href="/download" data-download>{DL}<span data-try-btn>download for mac</span></a>
      <a class="btn" href="/github/">{GH_MARK}<span>see the code</span></a>
    </div>
    <p class="try-req">macOS 14 or later · Apple silicon · no card, no trial</p>
  </div>
</dialog>
"""

FOOTER = f"""<footer class="site-footer">
  <div class="foot-cta">
    <img class="foot-zen" src="/assets/zen-happy.svg" alt="" width="104" height="104">
    <h2>zen is waiting in your notch.</h2>
    <div class="cta"><a class="btn btn-blue" href="/download" data-download>{DL}<span>download for mac</span></a><a class="btn" href="{GITHUB}" target="_blank" rel="noopener">{GH_MARK}<span>star it on github</span></a></div>
  </div>
  <div class="foot-main">
    <div class="foot-brand">
      <form class="notes" data-notes novalidate>
        <label for="notes-email">zen's notes</label>
        <p>News, tips and releases. Now and then, never spam.</p>
        <div class="notes-row"><input id="notes-email" type="email" name="email" required autocomplete="email" placeholder="you@example.com"><input class="notes-hp" type="text" name="website" tabindex="-1" autocomplete="off" aria-hidden="true"><button class="btn small" type="submit">sign up</button></div>
        <small data-notes-msg>One-click unsubscribe. <a href="/privacy/#email">Privacy</a></small>
      </form>
    </div>
    <div class="foot-col"><h3>product</h3><a href="/#features">features</a><a href="/#how">how it works</a><a href="/download" data-download>download</a><a href="/changelog/">changelog</a><a href="/roadmap/">roadmap</a></div>
    <div class="foot-col"><h3>open source</h3><a href="/github/">the code</a><a href="{GITHUB}" target="_blank" rel="noopener">github</a><a href="{GITHUB}/issues" target="_blank" rel="noopener">issues</a><a href="{GITHUB}/blob/main/LICENSE" target="_blank" rel="noopener">license</a></div>
    <div class="foot-col"><h3>help</h3><a href="/support/">support</a><a href="/install/">install help</a><a href="mailto:hello@pixelzen.app">email us</a><a href="/privacy/">privacy</a><a href="/terms/">terms</a></div>
    <div class="foot-col"><h3>made by</h3>
      <a class="by" href="https://x.com/hpx1107" target="_blank" rel="noopener"><img src="/assets/hpx1107.jpg" alt="" width="28" height="28">harsha palegar</a>
      <a class="by" href="https://x.com/khtx1505" target="_blank" rel="noopener"><img src="/assets/khtx1505.jpg" alt="" width="28" height="28">karthik</a>
    </div>
  </div>
  <canvas class="wordmark" data-wordmark aria-hidden="true"></canvas>
  <div class="game" data-game tabindex="0" role="application" aria-label="Zen runner. Press Space or tap to jump.">
    <canvas></canvas>
    <span class="score" data-score></span>
    <p class="hint" data-hint>PLAY WHILE IT DOWNLOADS · <span class="if-keys">PRESS SPACE</span><span class="if-touch">TAP</span> TO START</p>
  </div>
  <div class="credit">
    <span>© 2026 PixelZen · free and open source under the GNU AGPL v3</span>
    <span>Claude, ChatGPT and Skydive are trademarks of their owners. PixelZen is not affiliated with Anthropic or OpenAI.</span>
  </div>
</footer>
"""

ICON = '<img class="app-icon" src="/assets/icon/zen-256.png" alt="" width="104" height="104">'


def write(path, html):
    out = PUBLIC / path
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(html)


SITEMAP = ["/"]  # indexable pages, in nav order, for sitemap.xml


def page(path, title, desc, body, scripts="", noindex=False, current="", full=False, canonical=None):
    """An inner page. full: body is laid out edge to edge (no .page padding wrapper)."""
    robots = '<meta name="robots" content="noindex">\n  ' if noindex else ""
    main = f'<main id="content">\n{body}</main>\n' if full else f'<main id="content" class="page">\n{body}</main>\n'
    if canonical and not noindex and path == canonical.lstrip("/") + "index.html":
        SITEMAP.append(canonical)
    write(path, head(f"{title} · PixelZen", desc, robots, canonical=canonical, track=not noindex) + body_open(current) + main + HIRE + FOOTER
          + scripts + "</body>\n</html>\n")


# ---------------------------------------------------------------- signing in, the account page, welcome
# All four load /account.js (the page's part) after app.js; none is indexed.
ACCOUNT_JS = '<script src="/account.js" defer></script>\n'

page("signin/index.html", "Sign in", "Sign in to PixelZen with Google or your email.", f"""<div class="page-narrow signin">
  <div class="page-head">{ICON}<p class="eyebrow" id="si-eyebrow">SIGN IN</p><h1 id="si-title">Sign in to PixelZen.</h1>
    <p class="lede" id="si-lede">One free account for this site and every Mac you use PixelZen on. New here? Signing in makes your account.</p></div>
  <div class="panel" id="si-panel">
    <a class="btn btn-blue block" id="si-google" href="/api/auth/google/start?web=1&amp;next=%2Faccount%2F"><span class="g-mark" aria-hidden="true">G</span><span>CONTINUE WITH GOOGLE</span></a>
    <div class="or-line"><span>OR WITH YOUR EMAIL</span></div>
    <form class="field" id="si-form" novalidate>
      <input id="si-email" type="email" name="email" required autocomplete="email" placeholder="you@example.com" aria-label="Email">
      <input class="hp" type="text" name="website" tabindex="-1" autocomplete="off" aria-hidden="true">
      <button class="btn btn-blue" type="submit">EMAIL ME A LINK</button>
    </form>
    <p class="msg" id="si-msg" role="status"></p>
  </div>
  <div class="panel" id="si-sent" hidden>
    <h2>Check your email</h2>
    <p>We sent a sign-in link to <b id="si-to"></b>. Open it in this browser and you're in. It works once, for 15 minutes.</p>
    <p style="margin:0">Nothing there after a minute? Look in spam, or <a href="/signin/" id="si-again">use another email</a>.</p>
  </div>
  <p class="fine-print">Signing in agrees to the <a href="/terms/">Terms</a>. Your email is for your account, nothing else (<a href="/privacy/#account">Privacy</a>).</p>
</div>
""", noindex=True, current="signin", scripts=ACCOUNT_JS)

page("signin/email/index.html", "Sign in", "Finish signing in to PixelZen.", f"""<div class="page-narrow">
  <div class="page-head">{ICON}<p class="eyebrow">SIGN IN</p><h1 id="se-title">One press and you're in.</h1></div>
  <div class="panel" id="se-panel">
    <p id="se-msg">This link signs you in to PixelZen. It works once.</p>
    <button class="btn btn-blue" type="button" id="se-go">SIGN IN TO PIXELZEN</button>
  </div>
  <div class="panel" id="se-app" hidden>
    <h2>Back to PixelZen</h2>
    <p id="se-app-msg">PixelZen is signing you in. You can close this tab.</p>
    <div style="display:flex;gap:12px;flex-wrap:wrap"><a class="btn btn-blue" id="se-open" href="pixelzen://signed-in">OPEN PIXELZEN</a><a class="btn" href="/account/">YOUR ACCOUNT</a></div>
    <p class="fine-print" style="margin:18px 0 0">On your phone? Type the 6-digit code from the same email into PixelZen on your Mac.</p>
  </div>
</div>
""", noindex=True, current="signin", scripts=ACCOUNT_JS)

page("account/index.html", "Your account", "Your PixelZen account and its Macs.", f"""<div class="page-narrow account">
  <div class="page-head"><p class="eyebrow">ACCOUNT</p><h1 id="ac-title">Your account</h1>
    <p class="lede" id="ac-who"></p></div>
  <div class="panel" id="ac-wait"><div style="display:flex;align-items:center;gap:14px"><div class="spinner" aria-hidden="true"></div><p style="margin:0">Loading your account…</p></div></div>
  <div id="ac-plan" hidden>
    <div class="panel">
      <p class="eyebrow" id="ac-plan-eyebrow">YOUR PLAN</p>
      <h2 class="ac-plan-name" id="ac-plan-name"></h2>
      <p id="ac-plan-when"></p>
      <div class="ac-actions">
        <a class="btn btn-blue" href="/download" data-download>{DL}<span>DOWNLOAD FOR MAC</span></a>
        <a class="btn" href="{GITHUB}" target="_blank" rel="noopener">SOURCE ON GITHUB</a>
      </div>
      <p class="msg" id="ac-msg" role="status"></p>
    </div>
    <div class="panel">
      <h2 id="ac-macs-head">Your Macs</h2>
      <ul class="devices" id="ac-macs"></ul>
      <p style="margin:16px 0 0" id="ac-macs-help"></p>
    </div>
  </div>
  <div class="panel">
    <h2>Signed in as <span id="ac-email"></span></h2>
    <p>The same account signs PixelZen in on your Macs: open it and choose Google, or your email.</p>
    <button class="btn small" type="button" id="ac-signout">SIGN OUT</button>
  </div>
</div>
""", noindex=True, current="account", scripts=ACCOUNT_JS)

page("welcome/index.html", "Welcome", "Get PixelZen going on your Mac.", f"""<div class="page-narrow welcome">
  <div class="page-head">{ICON}<p class="eyebrow" id="wl-eyebrow">YOU'RE IN</p><h1 id="wl-title">Zen is on its way.</h1>
    <p class="lede" id="wl-lede">PixelZen is downloading. Four steps and Zen is in your notch.</p></div>
  <div class="panel wl-steps">
    <ol class="try-steps big">
      <li id="wl-step-dl"><span class="n">1</span><b>Open the download</b><span>Find PixelZen in your Downloads and drag it into Applications.</span></li>
      <li><span class="n">2</span><b>Open PixelZen</b><span>From Applications. Zen pops out of the notch.</span></li>
      <li><span class="n">3</span><b>Sign in, same account</b><span id="wl-who">With Google, or your email. Zen unlocks by itself.</span></li>
      <li><span class="n">4</span><b>Hold ⌥, say hi</b><span>Sign in to Claude or ChatGPT once, and Zen is ready to work.</span></li>
    </ol>
    <div class="ac-actions">
      <a class="btn btn-blue" href="/download" id="wl-again">{DL}<span>DOWNLOAD AGAIN</span></a>
      <a class="btn" href="/install/">INSTALL HELP</a>
    </div>
    <p class="fine-print" style="margin:14px 0 0" id="wl-dl-note">Download didn't start? Press Download again. MacOS 14 or later, Apple silicon.</p>
  </div>
  <div class="panel"><h2>Everything in one place</h2><p style="margin:0">Your account and its Macs are on <a href="/account/">your account page</a>. PixelZen is free and open source: <a href="{GITHUB}" target="_blank" rel="noopener">read the code on GitHub</a>.</p></div>
</div>
""", noindex=True, current="", scripts=ACCOUNT_JS)

# ---------------------------------------------------------------- releases
def changelog_entries():
    """site/changelog.json, newest first. A release published since (release.sh writes the update feeds before it
    deploys the site) is added from its feed's notes, so every release is recorded; edit its wording there.
    An entry marked "upcoming" is written ahead of its release: the builds that carry it show it in their What's new
    card, and the site leaves it out (changelog, roadmap, sitemap) until a feed publishes its version. Then it takes
    that release's build and date and loses the mark."""
    entries = json.loads(CHANGELOG.read_text())
    builds = {e["build"] for e in entries if not e.get("upcoming")}
    for name in ("update.json", "latest.json"):
        feed = PUBLIC / name
        if not feed.exists():
            continue
        try:
            release = json.loads(feed.read_text())
        except ValueError:
            continue
        if not release.get("version"):
            continue
        ahead = next((e for e in entries if e.get("upcoming") and e["version"] == release["version"]), None)
        if ahead is not None:
            del ahead["upcoming"]
            ahead["build"] = release["build"]
            ahead["date"] = (release.get("releasedAt") or date.today().isoformat())[:10]
            builds.add(release["build"])
            print(f"changelog: {release['version']} ({release['build']}) is out, as written ahead")
            continue
        if release.get("build") in builds:
            continue
        notes = release.get("notes") or ""
        sentences = [x.strip() + "." for x in notes.replace("\n", " ").split(". ") if x.strip()]
        entries.append({"version": release["version"], "build": release["build"],
                        "date": (release.get("releasedAt") or date.today().isoformat())[:10],
                        "title": f"PixelZen {release['version']}",
                        "changes": [x.rstrip(".") + "." for x in sentences] or ["Fixes and improvements."]})
        builds.add(release["build"])
        print(f"changelog: recorded {release['version']} ({release['build']}) from {name}")
    entries.sort(key=lambda e: e["build"], reverse=True)
    CHANGELOG.write_text(json.dumps(entries, indent=2, ensure_ascii=False) + "\n")
    return [e for e in entries if not e.get("upcoming")]


RELEASES = changelog_entries()

# ---------------------------------------------------------------- homepage
LATEST = RELEASES[0]
ORG = {"@type": "Organization", "@id": SITE + "/#org", "name": "PixelZen", "url": SITE + "/",
       "logo": SITE + "/assets/icon/zen-512.png", "email": "hello@pixelzen.app",
       "founder": [{"@type": "Person", "name": "Harsha Palegar", "url": "https://x.com/hpx1107"},
                   {"@type": "Person", "name": "Karthik", "url": "https://x.com/khtx1505"}]}
LD = {"@context": "https://schema.org", "@graph": [
    ORG,
    {"@type": "WebSite", "@id": SITE + "/#site", "name": "PixelZen", "url": SITE + "/", "publisher": {"@id": SITE + "/#org"}},
    {"@type": "SoftwareApplication", "name": "PixelZen", "url": SITE + "/",
     "description": "A free, open-source voice assistant that lives in your Mac's notch. Hold Option or say “Hey Zen”, "
                    "and Zen does it with the Claude or ChatGPT plan you already pay for.",
     "operatingSystem": "macOS 14 or later", "applicationCategory": "ProductivityApplication",
     "softwareVersion": LATEST["version"], "releaseNotes": SITE + "/changelog/", "downloadUrl": SITE + "/download",
     "image": SITE + "/assets/icon/zen-512.png", "screenshot": OG_IMAGE, "publisher": {"@id": SITE + "/#org"},
     "isAccessibleForFree": True, "license": "https://www.gnu.org/licenses/agpl-3.0.html", "codeRepository": GITHUB,
     "offers": {"@type": "Offer", "price": "0", "priceCurrency": "USD", "url": SITE + "/download",
                "availability": "https://schema.org/InStock"}},
]}
# ---------------------------------------------------------------- homepage pieces
def ask_bubble(text):
    """A request in a speech bubble; app.js types it when it comes into view (without it, the text is just there)."""
    return f'<p class="ask" data-type><span class="ask-full">{escape(text)}</span><span class="ask-live" aria-hidden="true"></span></p>'


WAVE = '<span class="wave" aria-hidden="true">' + "<i></i>" * 13 + "</span>"


def faq(items, first_open=True):
    return ('<div class="faq">' + "".join(
        f'<details{" id=\"new-mac\"" if "new Mac" in q else ""}{" open" if i == 0 and first_open else ""}><summary>{q}</summary><div><p>{a}</p></div></details>'
        for i, (q, a) in enumerate(items)) + "</div>")


def strike_bar():
    """The line through "skydive": rows of pixel blocks with ragged ends, stretched over the word."""
    rows = ["..##.#######################.######################..", ".####################################################.",
            "######################################################", ".#####################################################",
            "...####.######################.####################.#."]
    return (f'<svg class="cut" viewBox="0 0 {len(rows[0])} {len(rows)}" preserveAspectRatio="none" shape-rendering="crispEdges" '
            f'aria-hidden="true"><path d="{px_path([r.ljust(54, ".") for r in rows])}"/></svg>')


# The hero's desktop. Each thing has a place for a wide screen (x and y, from the left or right edge) and, if it stays on
# a phone, a second one (data-phone). All of it is decoration: app and page work the same without it.
def desk_win(name, title, side, x, y, w, rot=0, show="", ratio="16 / 9"):
    return (f'<div class="thing dwin t-{name} {show}" data-thing="win" style="{side}:{x}%;top:{y}px;width:{w}px;--r:{rot}deg;--ratio:{ratio}">'
            f'<div class="win"><div class="win-bar"><span class="lights"><i data-shut></i><i></i><i></i></span></div>'
            f'<div class="win-in">{clip(name)}</div></div><span class="cap">{title}</span></div>')


def desk_icon(sprite_name, label, side, x, y, px=3, rot=0, show="", extra=""):
    cap = f'<span class="cap">{label}</span>' if label else ""
    return (f'<div class="thing dicon {show}" data-thing="icon"{extra} style="{side}:{x}%;top:{y}px;--r:{rot}deg">'
            f'{art(sprite_name, px)}{cap}</div>')


DESK = "".join([
    desk_win("before", "before-zen.mov", "left", 2.6, 104, 132, 0, "lg", "400 / 640"),
    desk_win("draws", "it-draws.mov", "left", 22, 76, 204, 0, "md"),
    desk_win("pointer", "own-pointer.mov", "left", 3.4, 432, 236, 0, "md"),
    desk_win("dictate", "the-ums-go.mov", "left", 8.5, 668, 178, 0, "xl"),
    desk_win("takeover", "grab-the-mouse.mov", "right", 14, 92, 232, 0, "md"),
    desk_win("play", "out-to-play.mov", "right", 2.4, 344, 206, 0, "lg"),
    desk_win("show-me", "right-there.mov", "right", 4.6, 596, 238, 0, "lg"),
    desk_icon("folder", "screenshots", "left", 16.6, 300, 3, 0, "md p1"),
    desk_icon("folder", "invoices", "right", 20.5, 420, 3, 0, "lg"),
    desk_icon("trash", "trash", "right", 3.2, 118, 4, 0, "md p2", ' data-trash'),
    desk_icon("floppy", "", "left", 14.8, 112, 3, -8, "lg p3"),
    desk_icon("heart", "", "right", 34.5, 112, 3, 6, "lg p4"),
    desk_icon("cup", "", "left", 22.4, 596, 4, 0, "xl"),
    desk_icon("ball", "", "left", 39.5, 130, 2, 0, "lg"),
    '<div class="thing dicon stamp lg p5" data-thing="icon" style="right:22.5%;top:300px;--r:-9deg"><b>free</b><span>AGPL-3.0</span></div>',
])

DEMOS = [
    ("put tomorrow's flights in my calendar", "you say it. it gets done.", "ask", "calendar",
     "Files, apps, tabs, reminders, email drafts. Zen plans the steps, runs them, and tells you out loud when it's finished.",
     "Zen adds two flights to the calendar, makes a deck and finds a café, one request after another."),
    ("add coffee with alex at two", "it brings its own pointer.", "pointer", "own-pointer",
     "Zen glides to each button with a pointer of its own, so you can follow every click. The notch names each step as it happens.",
     "Zen's own pointer presses New Event in a calendar while the notch shows each step."),
    ("where do i turn on filevault?", "or it shows you where.", "show-me", "system settings",
     "Ask where something is and Zen points at the real button, with a short caption, one step at a time.",
     "Zen points at the FileVault button in System Settings."),
    ("clear out my duplicate files", "it asks before the scary bits.", "asks-first", "needs your ok",
     "Deleting, sending, buying: Zen stops, outlines what it means to press, and waits for your yes. Deleted files go to the Trash.",
     "Zen asks before moving 14 files to the Trash."),
    ("so, um, i think we should, uh, ship it friday", "the ums go. your words stay.", "dictate", "new message",
     "Hold ⇧⌥ and talk into any text field. Say “make it shorter” right after and Zen rewrites it in place.",
     "Dictation types “So I think we should ship it Friday.” and leaves out the ums."),
]


def demo_row(i, d):
    ask, title, video, window, text, alt = d
    return f"""<article class="demo{" flip" if i % 2 else ""}" data-demo>
  <div class="demo-copy">{WAVE}{ask_bubble(ask)}<h3>{title}</h3><p>{text}</p></div>
  <div class="demo-frame">{win(window, clip(video, alt))}</div>
</article>
"""


ASKS = [
    ("calendar", "What's on today? And move the 3 o'clock to 4.", "Reads your day out loud, then moves it."),
    ("finder", "Put every screenshot from this week in one folder.", "Tidies up while you keep typing."),
    ("mail", "Draft a reply to Priya saying Friday works.", "Writes it, then asks before sending."),
    ("chrome", "Close all my tabs and remind me to call Mom at 9.", "Clears the desk. Then naps too."),
    ("preview", "Summarize this.", "Reads the whole document, not just the part on screen."),
    ("terminal", "Run the tests and fix the one that fails.", "Runs in the background. Ask how it's going any time."),
    ("figma", "Make this one blue.", "Hover and say “this”. Zen knows what's under your pointer."),
    ("notes", "Make it shorter.", "Rewrites what you just dictated, right where it is."),
    ("zen", "Remember that I prefer Chrome.", "Kept in a folder on your Mac that you can open and edit."),
]
TINTS = ["mint", "sky", "pink", "amber", "violet", "mint", "pink", "amber", "sky"]

BEATS = [
    ("hold ⌥", "Zen pops out of the notch. Or just say “Hey Zen”."),
    ("say it", "Your words appear as you talk. Your voice never leaves the Mac."),
    ("zen works", "Each step shows in the notch. Keep typing, it won't get in the way."),
    ("done", "A happy face, a short spoken reply, then back to napping."),
]
FILES = "".join(f'<div class="file"><span class="thumb"></span><span>Screenshot 9.{30 + i}.png</span></div>' for i in range(8))

CLONE = "git clone https://github.com/harshapalegar/pixelzen.git\ncd pixelzen\n./build.sh --install --run"


def terminal(title, lines, copy, cls=""):
    body = "".join(f'<span class="t-{kind}">{text}</span>\n' for kind, text in lines)
    return (f'<div class="win term {cls}"><div class="win-bar"><span class="lights" aria-hidden="true"><i></i><i></i><i></i></span>'
            f'<span class="win-title">{title}</span><button class="copy" type="button" data-copy="{escape(copy)}">copy</button></div>'
            f'<pre class="win-in" tabindex="0" aria-label="{title}">{body}</pre></div>')


BUILD_LINES = [("cmd", "git clone https://github.com/harshapalegar/pixelzen.git"), ("cmd", "cd pixelzen"),
               ("cmd", "./build.sh --install --run"), ("out", "builds the app and zen-brain, then opens PixelZen")]

HOME_FAQ = [
    ("what is pixelzen?", "A voice assistant that lives in your Mac's notch. Hold Option (or say “Hey Zen”), say what you need, and Zen, a small cloud, does it on your Mac: apps, files, the browser, your screen. Then it tells you when it's done."),
    ("is it really free?", "Yes. Every feature and every update, on up to 10 Macs. No trial, no paid tier, no card. Zen thinks with the Claude Pro or Max plan, or the ChatGPT Plus or Pro plan, you already pay for."),
    ("is my voice private?", "Your voice never leaves your Mac. Open-source models on the Mac itself turn speech into text and give Zen its voice. Settings, memories and conversations are plain files in <code>~/.pixelzen</code>. What you ask goes to Claude or ChatGPT, on your own account."),
    ("does zen watch my screen?", "No. Zen looks only when a request needs it, and never records in the background. Password fields are blacked out, and nothing is read while the Mac is locked."),
    ("is it always listening?", "Only if you turn on “Hey Zen”. Otherwise the microphone is on while you talk with Zen and off a few seconds later. With “Hey Zen” on, what it hears is checked on your Mac, kept in memory for a few seconds, and never saved or sent."),
    ("can it do something i didn't ask for?", "Zen acts on what you ask, and stops before anything risky like deleting, sending or buying. You choose how much it may do on its own in Settings → Privacy. Move your mouse and it lets go at once."),
    ("do i need a mac with a notch?", "No. It's made for the notch and the new MacBook Pro's camera island, and works on any Apple silicon Mac on macOS 14 or later. Without a notch, Zen sits in a small island at the top of your screen."),
    ("why do i sign in?", 'So your Macs share one account and we can tell you when a new one starts using it. It\'s your email and nothing else. <a href="/privacy/#account">Privacy</a> has the details.'),
]

home = head(
    "PixelZen: the free voice assistant in your Mac's notch",
    "Hold Option, say it, and Zen does it on your Mac, with the Claude or ChatGPT plan you already pay for. Free and "
    "open source.",
    canonical="/",
    og_desc="A voice assistant that lives in your Mac's notch. Hold Option, say it, and Zen does it. Free and open source.",
    extra_head="""  <script src="/home.js" defer></script>
  <script type="application/ld+json">
  """ + json.dumps(LD, ensure_ascii=False, separators=(",", ":")) + """
  </script>
""") + body_open("", ' class="home"') + f"""<main id="content">

<section class="desk" id="top" data-desk aria-labelledby="hero-title">
  <canvas class="dots" data-dots aria-hidden="true"></canvas>
  <div class="things" data-things aria-hidden="true">{DESK}</div>
  <div class="hero">
    <h1 id="hero-title" data-strike>
      <span class="was"><s>skydive</s>{strike_bar()}</span>
      <span class="now">use pixelzen</span>
      <span class="hero-zen" id="heroZen" aria-hidden="true"><span class="chute">{art("chute", 5)}</span><span class="bob"></span></span>
      <span class="cutter" aria-hidden="true">{art("arrow", 3)}</span>
    </h1>
    <p class="hero-sub">the free, open-source assistant that lives in your mac's notch. <br>hold a key, say it, and zen does it.</p>
    <div class="cta">
      <a class="btn btn-blue big" href="/download" data-download>{DL}<span>download for mac</span></a>
      <a class="btn big" href="/github/">{GH_MARK}<span>see the code</span></a>
    </div>
    <p class="hero-fine"><span>free forever. macos 14 or later, apple silicon</span><button class="psst" type="button" data-psst><span class="key">⌥</span><span class="if-keys">hold option right now. zen's up there.</span><span class="if-touch">tap the notch. zen's up there.</span></button></p>
  </div>
  <figure class="film" id="film">
    <div class="film-in"><video data-film playsinline preload="none" poster="/film/hello.jpg" aria-label="The PixelZen film, one minute"><source src="/film/hello.mp4" type="video/mp4"></video>
    <button class="btn glass" type="button" data-play><svg width="14" height="16" viewBox="0 0 7 8" shape-rendering="crispEdges" aria-hidden="true"><path fill="currentColor" d="M0 0h2v1h1v1h2v1h1v1h1v0h-1v1h-1v1h-2v1h-1v1h-2z"/></svg><span>play the film</span></button></div>
    <figcaption class="cap">hello-zen.mov · 1 min, sound on</figcaption>
  </figure>
</section>

<section class="demos" id="features" aria-label="What Zen does">
{"".join(demo_row(i, d) for i, d in enumerate(DEMOS))}</section>

<section class="story" id="how" data-story aria-labelledby="how-title">
  <div class="story-pin">
    <div class="section-head"><h2 id="how-title">one key. four beats.</h2></div>
    <div class="story-body">
      <ol class="beats">{"".join(f'<li class="beat" data-beat="{i}"><span class="n">{i + 1}</span><div><b>{t}</b><span>{d}</span></div></li>' for i, (t, d) in enumerate(BEATS))}</ol>
      <div class="screen" data-screen aria-hidden="true">
        <canvas class="sky" data-sky="dusk"></canvas>
        <div class="menubar-mini"><b>Finder</b><span>Thu 9:41</span></div>
        <div class="island" data-island><div class="in">
          <div class="i-top"><div class="i-zen"><span class="mini" data-mini></span><i></i></div><div class="i-right" data-right></div></div>
          <div class="i-main" data-main></div>
          <div class="i-foot" data-foot></div>
        </div></div>
        <div class="files">{FILES}</div>
        <div class="folder" data-folder>{art("folder", 3)}<span>Screenshots</span></div>
        <div class="keyhint"><span class="keycap" data-key>⌥</span><span data-keylabel>HOLD OPTION</span></div>
      </div>
    </div>
  </div>
</section>

<section class="why" aria-label="Why PixelZen is free">
  <canvas class="ribbon" data-ribbon aria-hidden="true"></canvas>
  {win("notes", '''<p>your mac has had a notch since 2021. it has never done a thing.</p>
    <p>we thought somebody should live there.</p>
    <p>so we made zen. it hears you on your own mac, works with the ai plan you already have, and goes back to napping when it's done.</p>
    <p>something that can click for you should be something you can read. <mark>so every line is open source, and it's free.</mark></p>
    <p>try it, break it, send a pull request.</p>
    <div class="sign"><span class="faces"><img src="/assets/hpx1107.jpg" alt="" width="36" height="36"><img src="/assets/khtx1505.jpg" alt="" width="36" height="36"></span><span>harsha and karthik,<br>who made zen</span>''' + art("heart", 3) + "</div>", "note")}
</section>

<section class="asks" aria-labelledby="asks-title">
  <div class="just-ask"><h2 id="asks-title">just ask</h2><div class="just-ask-roll" aria-hidden="true">{"<span>just ask</span>" * 9}</div></div>
  <div class="ask-wall">{"".join(win(app, f'<q>{escape(q)}</q><p>{escape(a)}</p>', f"tint-{t} reveal", "article") for (app, q, a), t in zip(ASKS, TINTS))}</div>
</section>

<section class="skyline" id="free" aria-labelledby="free-title">
  <canvas class="sky" data-sky aria-hidden="true"></canvas>
  <div class="skyline-in">
    <div class="section-head"><h2 id="free-title">free. and open source.</h2><p>No plans to compare. Here's all of it.</p></div>
    <div class="trio">
      {win("pixelzen", f'<h3>the app</h3><b class="huge">$0</b><p class="per">forever, no card needed</p><a class="btn" href="/download" data-download>get it</a><ul class="ticks"><li>every feature</li><li>every update</li><li>up to 10 Macs on one account</li><li>nothing to cancel</li></ul>', "reveal")}
      {win("source", f'<h3>the code</h3><b class="huge">100%</b><p class="per">on github, under the AGPL-3.0</p><a class="btn btn-blue" href="/github/">read it</a><ul class="ticks"><li>the Mac app, in Swift</li><li>zen’s brain, in TypeScript</li><li>this site and its sign-in</li><li>one script to build it all</li></ul>', "reveal")}
      {win("your ai", f'<h3>the thinking</h3><b class="huge">yours</b><p class="per">the plan you already pay for</p><a class="btn" href="/install/">what you need</a><ul class="ticks"><li>Claude Pro or Max</li><li>or ChatGPT Plus or Pro</li><li>we never see your password</li><li>we never bill you for AI</li></ul>', "reveal")}
    </div>
    {terminal("terminal", [("say", "or build it yourself"), *BUILD_LINES], CLONE, "reveal")}
  </div>
</section>

<section class="section narrow" id="faq" aria-labelledby="faq-title">
  <div class="section-head"><h2 id="faq-title">questions, answered</h2><p>Something else? <a href="mailto:hello@pixelzen.app">hello@pixelzen.app</a>. A person writes back.</p></div>
  {faq(HOME_FAQ)}
</section>
</main>
""" + HIRE + FOOTER + "</body>\n</html>\n"
write("index.html", home)

# ---------------------------------------------------------------- /github/: the code, how to build it, the license (old /pricing/ links land here)
TREE = f"{GITHUB}/tree/main/"
REPO = [
    ("src/swift", "the Mac app: the notch, the keys, hearing, speaking, screen control"),
    ("src/typescript", "zen-brain: talks to Claude or ChatGPT, runs tasks, keeps memory"),
    ("site", "this website and the sign-in API behind it"),
    ("tests", "Swift, TypeScript and API tests; ./test.sh runs them all"),
    ("docs", "how the parts work and why they are built that way"),
    ("third_party", "the open-source work PixelZen stands on, with every license"),
]
REPO_FILES = [("README.md", "start here"), ("CONTRIBUTING.md", "how to send a change"), ("LICENSE", "GNU AGPL v3"), ("SECURITY.md", "found a hole? tell us here")]
GITHUB_FAQ = [
    ("what does the license let me do?", f'Use it, read it, change it and build it. If you share a changed version, or run one for other people over a network, publish your full source under the same license. The license covers the code; the PixelZen name and the Zen mascot stay with us, so give a fork its own name and icon. Third-party parts keep their own licenses, listed in <a href="{GITHUB}/blob/main/third_party/ACKNOWLEDGEMENTS.md" target="_blank" rel="noopener">ACKNOWLEDGEMENTS.md</a>.'),
    ("is pixelzen really free?", "Yes. Every feature, every update, on up to 10 Macs. It used to be a yearly subscription; it's free for everyone now, including anyone who paid before."),
    ("i paid for a plan before. what happens now?", 'Nothing changes on your Macs: Zen keeps working, now free. Your subscription has been cancelled, so you won\'t be charged again. Questions? Email <a href="mailto:hello@pixelzen.app">hello@pixelzen.app</a>.'),
    ("do i have to sign in if i build it myself?", "Local builds can skip sign-in: run the app with <code>ZEN_LICENSE_BYPASS=1</code>. The README lists the other switches."),
    ("i found a bug. where does it go?", f'In <a href="{GITHUB}/issues" target="_blank" rel="noopener">GitHub issues</a>. Say what you asked, what happened, and your macOS version. Security problems go to the address in <a href="{GITHUB}/blob/main/SECURITY.md" target="_blank" rel="noopener">SECURITY.md</a> instead.'),
    ("do i need claude or chatgpt?", "Yes. Zen thinks with the Claude Pro or Max plan, or the ChatGPT Plus or Pro plan, you already pay for. PixelZen never sees your password and never bills you for AI."),
]
repo_rows = "".join(f'<li><a href="{TREE}{p}" target="_blank" rel="noopener">{art("folder", 1, "row-ico")}<b>{p}</b><span>{d}</span></a></li>' for p, d in REPO)
repo_rows += "".join(f'<li><a href="{GITHUB}/blob/main/{p}" target="_blank" rel="noopener"><i class="row-file"></i><b>{p}</b><span>{d}</span></a></li>' for p, d in REPO_FILES)

page("github/index.html", "On GitHub", "PixelZen is free and open source under the AGPL-3.0. Read every line, build it with one script, and send a change.",
     f"""<section class="page-hero dotted" aria-labelledby="g-title">
  <h1 id="g-title">read every line of zen.</h1>
  <p>It can press buttons on your Mac, so you should be able to check how. The app, its brain and this site are all on GitHub, free, under the AGPL-3.0.</p>
  <div class="cta"><a class="btn btn-blue big" href="{GITHUB}" target="_blank" rel="noopener">{GH_MARK}<span>open on github</span></a><a class="btn big" href="/download" data-download>{DL}<span>just get the app</span></a></div>
  {win("harshapalegar / pixelzen", f'<div class="repo-head"><span class="branch">main</span><span>PixelZen {LATEST["version"]}, {date.fromisoformat(LATEST["date"]).day} {date.fromisoformat(LATEST["date"]).strftime("%B %Y")}</span><a href="/changelog/">what changed</a></div><ul class="repo">{repo_rows}</ul>', "repo-win")}
</section>

<section class="section" id="build" aria-labelledby="b-title">
  <div class="split">
    <div class="split-copy"><h2 id="b-title">three lines to your own copy.</h2><p>You need Bun, Swift (Xcode or the Command Line Tools) and an Apple silicon Mac. The first build fetches what it needs and takes a few minutes.</p><p><a href="{GITHUB}#build-it-yourself" target="_blank" rel="noopener">The README has the details</a>, with switches for local builds and how to run your own sign-in server.</p></div>
    {terminal("build it yourself", [*BUILD_LINES, ("cmd", "./test.sh"), ("out", "type check, TypeScript, API and Swift tests")], CLONE)}
  </div>
</section>

<section class="skyline" aria-labelledby="m-title">
  <canvas class="sky" data-sky aria-hidden="true"></canvas>
  <div class="skyline-in">
    <div class="section-head"><h2 id="m-title">how it fits together</h2><p>Your voice and your files stay inside the big window.</p></div>
    <div class="map">
      {win("your mac", f'''<div class="map-pair">
        <div class="part"><img src="/assets/zen-listen.svg" alt="" width="64" height="64"><h3>PixelZen.app</h3><p>Swift. The notch, the keys, on-device hearing and speech, and the hands that press buttons.</p></div>
        <span class="wire" aria-hidden="true"></span>
        <div class="part">{art("floppy", 4)}<h3>zen-brain</h3><p>TypeScript on Bun. Plans the work, runs background tasks, asks before risky steps.</p></div>
      </div>
      <p class="map-disk">{art("folder", 2)}<span><code>~/.pixelzen</code> settings, memories and conversations, as plain files</span></p>''', "map-mac")}
      <div class="map-out">
        {win("your ai plan", "<h3>Claude or ChatGPT</h3><p>Gets what you asked, through Claude Code or Codex, signed in as you.</p>", "", "div")}
        {win("pixelzen.app", "<h3>sign-in</h3><p>Gets your email and one check-in a day. Never your voice, requests or files.</p>", "", "div")}
      </div>
    </div>
  </div>
</section>

<section class="section" aria-labelledby="l-title">
  <div class="section-head"><h2 id="l-title">the license, in plain words</h2><p>The <a href="{GITHUB}/blob/main/LICENSE" target="_blank" rel="noopener">full AGPL-3.0 text</a> is what counts. This is the gist.</p></div>
  <div class="trio">
    {win("you can", '<ul class="ticks"><li>use it anywhere, at work too</li><li>read it and learn from it</li><li>change it and build your own</li><li>share it, changed or not</li></ul>', "tint-mint")}
    {win("if you share it", '<ul class="ticks also"><li>share your full source as well</li><li>keep it under the AGPL-3.0</li><li>same if others use it over a network</li><li>keep the copyright notices</li></ul>', "tint-amber")}
    {win("please don’t", '<ul class="ticks nos"><li>ship a closed-source fork</li><li>call your fork PixelZen</li><li>use the Zen mascot for it</li></ul>', "tint-pink")}
  </div>
</section>

<section class="section" aria-labelledby="c-title">
  <div class="split">
    <div class="split-copy"><h2 id="c-title">send us something.</h2><p>A typo, a fix, a feature from <a href="/roadmap/">the roadmap</a>. Small changes are easiest to say yes to.</p><div class="cta left"><a class="btn" href="{GITHUB}/issues" target="_blank" rel="noopener">browse issues</a><a class="btn" href="{GITHUB}/blob/main/CONTRIBUTING.md" target="_blank" rel="noopener">contributing guide</a></div></div>
    <ol class="todo">
      <li><b>Find something to fix</b><span>An open issue, or a thing that annoyed you today.</span></li>
      <li><b>Fork it and make a branch</b><span>Keep it to one change.</span></li>
      <li><b>Run <code>./test.sh</code></b><span>Types, tests and Swift formatting, all in one.</span></li>
      <li><b>Open a pull request</b><span>Say what you changed and how you checked it. A person reviews it.</span></li>
    </ol>
  </div>
</section>

<section class="section narrow" id="faq" aria-labelledby="gf-title">
  <div class="section-head"><h2 id="gf-title">questions, answered</h2></div>
  {faq(GITHUB_FAQ)}
</section>
""", current="github", full=True, canonical="/github/")

# ---------------------------------------------------------------- download (fallback until a release sets /download)
INSTALL = f"""<div class="page-narrow">
  <div class="page-head">{ICON}<h1>Get Zen on your Mac.</h1>
    <p style="margin:0;font-size:17px;color:var(--ink-3)">Free and open source. Open it, sign in with Google or your email, and Zen is ready.</p>
    <div class="cta left"><a class="btn btn-blue" href="/download" data-download>{DL}<span>DOWNLOAD FOR MAC</span></a><a class="btn" href="{GITHUB}" target="_blank" rel="noopener">BUILD FROM SOURCE</a></div>
    <p class="fine-print" style="margin:0">macOS 14 Sonoma or later, Apple silicon (M1 and newer).</p>
  </div>
  <div class="panel"><h2>Install in three steps</h2>
    <ol class="steps-list">
      <li><b>Open the download</b> and drag PixelZen into Applications.</li>
      <li><b>Open PixelZen.</b> Zen explains the microphone and Accessibility permissions before macOS asks.</li>
      <li><b>Sign in to Claude or ChatGPT</b>, then hold Option and say hi.</li>
    </ol>
  </div>
  <div class="panel"><h2>Another Mac?</h2><p style="margin:0">Open PixelZen there and sign in with the same account (Google or email): it unlocks on its own. Your Macs are on <a href="/account/">your account page</a>.</p></div>
  <div class="panel"><h2>Build it yourself</h2><p style="margin:0">PixelZen is open source. Clone <a href="{GITHUB}" target="_blank" rel="noopener">the repository</a> and run <code>./build.sh</code>; the README has the details.</p></div>
  <div class="panel"><h2>You'll also need</h2><p style="margin:0">A Claude Pro or Max plan, or a ChatGPT Plus or Pro plan. Zen uses the one you already pay for.</p></div>
</div>
"""
page("install/index.html", "Download", "Download PixelZen for Mac: install steps and requirements.", INSTALL, current="download", canonical="/install/")

page("download/index.html", "Download", "Download PixelZen for Mac.", INSTALL, current="download", canonical="/install/")

# ---------------------------------------------------------------- legal
page("privacy/index.html", "Privacy", "What PixelZen keeps on your Mac, and the little it sends anywhere else.", """<article class="page-narrow legal">
  <div class="page-head"><h1>Privacy</h1><p class="updated">Last updated: December 16, 2026</p></div>
  <p>PixelZen is free and open source, so you don't have to take this page's word for it: every line of the app and of pixelzen.app's sign-in API is on <a href="https://github.com/harshapalegar/pixelzen">GitHub</a>.</p>
  <h2>What stays on your Mac</h2>
  <p>Your settings, memories, conversation history and dictation history are plain files in <code>~/.pixelzen</code> on your Mac. We have no copy.</p>
  <p>Speech never leaves your Mac: listening (Parakeet and Apple's on-device speech), silence detection (Silero) and Zen's voice (Kokoro) run on your Mac, even offline.</p>
  <p>“Hey Zen” is off until you turn it on. While it's on, the microphone stays on so Zen can hear its name (macOS shows the orange dot). That sound is checked on your Mac, kept in memory for a few seconds, and never recorded, saved or sent anywhere. Only what you ask after “Hey Zen” becomes a request.</p>
  <p>Report a Problem (in Zen's menu) prepares a local diagnostic note and shows you all of it before anything leaves your Mac—what you said is included only if you tick it. Sending opens a draft in your own Mail app; nothing is uploaded automatically.</p>
  <h2>What goes to the engine you choose</h2>
  <p>To do what you ask, Zen sends your request (the text of what you said or typed, and any files you attach or screenshots it takes for the request) to the assistant you picked: Claude, through the Claude Code app on your Mac, or ChatGPT, through OpenAI's Codex app on your Mac. Both use your own account and plan, and their own privacy policies apply. PixelZen never sees your Claude or ChatGPT password.</p>
  <p>With each spoken request, Zen also sends a short note of what was in front of you as you spoke, read from the screen as text, so “this” and “here” need no screenshot: the app and its window title, the file or web page it shows, the text field you were in and some of what it held, and any text you had selected. It never includes what's in a password field, nothing from a password manager but its name, and nothing at all while the Mac is locked or Mac control is off (Settings → Privacy).</p>
  <p>So it can answer the way you like, the assistant also gets the list of what Zen remembers (and reads a memory when it bears on the request), and your answer style in full when you've set one.</p>
  <h2 id="account">Signing in</h2>
  <p>PixelZen asks you to sign in, with Google or with your email, so it follows you to every Mac you use. Your account is your email address: Google and an email link for the same address are the same account.</p>
  <p>With Google, we receive only your email address, your name and Google's account id; we never see your password, mail or files. With your email, we send you a sign-in link (from the app, with a 6-digit code too) that works once, for 15 minutes; we keep a one-way hash of it until it's used or runs out. We keep your email and your name if Google gave it.</p>
  <p>Signed in on pixelzen.app, your browser keeps two cookies of ours for 30 days: <code>pz_session</code>, a signed note of which account you are (your browser's scripts can't read it), and <code>pz_in</code>, which only tells the site's menu to say “Account”. Signing out removes both.</p>
  <h2>Paying</h2>
  <p>There's nothing to pay: PixelZen is free. If you bought a plan before it went free (until December 16, 2026), Dodo Payments, our payment partner then, handled your card; we never saw your card number. We keep the records of those orders (email, plan, amount, payment ids) for as long as the law requires for tax.</p>
  <h2>Your account on your Macs</h2>
  <p>When you sign in, and about once a day after that (and after each update), the app contacts pixelzen.app with your account's plan id, a one-way hash of your Mac's hardware id (we never receive the id itself), your Mac's name as shown in System Settings, and the app version. We use this only to count how many Macs use your account, to let you move between them, and in emails about your Macs.</p>
  <h2>Updates</h2>
  <p>PixelZen checks pixelzen.app for new versions. That request contains the app version and nothing about you.</p>
  <h2 id="email">Email</h2>
  <p>We email you about your account: the sign-in links you ask for, and notices when a Mac starts or can't start using your account. These always arrive.</p>
  <p>Zen's notes (news, tips and release notes) go only to people who ask: sign up with your email, then confirm from the email we send. For the list we keep your email address, your name if you give it, when and from which network address you signed up and confirmed, and which notes we sent you. To learn what's useful, the notes record when they're opened (through a tiny image) and which links you click (links pass through mail.pixelzen.app first). They're sent from hello@pixelzen.app through Amazon Web Services' email service. Every note has a one-click unsubscribe, and we never share or sell the list.</p>
  <p>When you write to hello@pixelzen.app we keep your message so we can answer it and see past conversations.</p>
  <h2 id="website">This website</h2>
  <p>pixelzen.app counts visits with its own analytics, which we run ourselves on Cloudflare and serve from pixelzen.app. No ad or analytics company receives it. On the public pages it records the page you open, the site or campaign link that sent you, your browser, system and screen size, your country and city as worked out from your network address, how long the page stays open, and whether you click Hire or Download. Your network address itself isn't stored. Two first-party cookies hold random IDs so repeat visits count once: <code>ml_vid</code>, for up to a year, and <code>ml_sid</code>, for 30 minutes of activity. They say nothing about who you are. Order pages don't load it.</p>
  <p>Links we share in posts and messages (pixelzen.app/go/…) count each click as a daily total, with nothing about who clicked, then open the page tagged with where the link was shared. Links in our emails, and links from the PixelZen app, are tagged the same way. When a link from an ad or a social site carries a click ID, we note only which site added it, never the ID itself.</p>
  <p>It switches itself off when your browser sends Global Privacy Control or Do Not Track. To switch it off in this browser, open any page with <a href="/?ml_ignore=true">?ml_ignore=true</a> after the address. We use it only to see what's useful, never for ads, and we never share or sell it.</p>
  <p>We sell nothing about you to anyone. The footer game keeps your high score in your own browser. So nobody can flood sign-in, starting one (or asking for a sign-in email) leaves a one-way hash of your network's address with us for about an hour.</p>
  <h2>Deleting your data</h2>
  <p>Email <a href="mailto:hello@pixelzen.app">hello@pixelzen.app</a> and we'll delete your account and its Macs, your place on Zen's notes and your messages to us, except what the law requires us to keep for tax from before PixelZen went free.</p>
</article>
""", canonical="/privacy/")

page("terms/index.html", "Terms", "The terms for using PixelZen.", """<article class="page-narrow legal">
  <div class="page-head"><h1>Terms</h1><p class="updated">Last updated: December 16, 2026</p></div>
  <h2>The app</h2>
  <p>PixelZen is a macOS assistant that lives in the notch. It works through the Claude Code or Codex app on your Mac, signed in with your own Claude or ChatGPT plan, which you pay for separately.</p>
  <h2>Free and open source</h2>
  <p>PixelZen is free. Signing in with Google or your email gives you every feature and every update on up to 10 Macs, at no charge.</p>
  <p>PixelZen's source code is published on <a href="https://github.com/harshapalegar/pixelzen">GitHub</a> under the GNU Affero General Public License version 3 (AGPL-3.0-only). It lets you use, study, modify and redistribute the code, as long as anything you distribute based on it, or run for others over a network, is released under the same license with its complete source code. The license covers the code only: the PixelZen name, the Zen mascot and the logo may not be used for other products. Third-party components inside the app are covered by their own licenses, listed in the repository's <code>third_party</code> folder and in the app under Settings → Account → Acknowledgements.</p>
  <p>The PixelZen and Zen names and the Zen mascot identify our builds. If you ship your own build, please give it another name and icon so people can tell it apart from ours.</p>
  <h2 id="refunds">Plans bought before PixelZen went free</h2>
  <p>Until December 16, 2026, PixelZen was a yearly subscription sold through Dodo Payments. Those subscriptions are cancelled and won't renew; their Macs keep working, free. Questions about a past charge? Email <a href="mailto:hello@pixelzen.app">hello@pixelzen.app</a>.</p>
  <h2>Your engine and your account</h2>
  <p>Requests you make through Zen count against your own Claude or ChatGPT plan and are subject to Anthropic's or OpenAI's terms. PixelZen is not affiliated with either.</p>
  <h2>Acting on your Mac</h2>
  <p>Zen can operate apps, files and the web on your behalf. You choose how much it may do without asking (Settings → Privacy). Zen moves deleted files to the Trash rather than erasing them, but you remain responsible for what you ask it to do, so check its confirm cards before allowing risky steps.</p>
  <h2>No warranty</h2>
  <p>PixelZen is provided as is, without warranty of any kind, as sections 15 and 16 of the AGPL-3.0 say. To the extent the law allows, we aren't liable for any claim, damages or other liability arising from PixelZen or its use.</p>
</article>
""", canonical="/terms/")

HELP = [
    ("/install/", "download", "bg-amber", "Get PixelZen", "Download it, open it and sign in with Google or your email."),
    ("#new-mac", "mac", "bg-sky", "New Mac", "Sign in with the same account and move Zen over."),
    ("https://github.com/harshapalegar/pixelzen/issues", "code", "bg-mint", "Found a bug?", "Open an issue on GitHub, or send a pull request."),
    ("mailto:hello@pixelzen.app?subject=Zen%20is%20stuck", "wrench", "bg-pink", "Zen is stuck", "Mic, permissions or sign-in acting up? Tell us what you see."),
]
SUPPORT_FAQ = [
    ("Do I need a MacBook with a notch?", "It's made for the notch and the new MacBook Pro's camera island, and it works on any Apple silicon Mac on macOS 14 or later. Without either, Zen lives in an island at the top of your screen."),
    ("Is Zen always listening?", "Only if you turn on “Hey Zen”. Otherwise the microphone is on only while you talk with Zen: while you hold Option, and around its replies so you can answer or interrupt. A few seconds later it's off again. With “Hey Zen” on, the mic stays on so Zen can hear its name, and macOS shows the orange dot. What it hears is checked on your Mac, kept in memory for a few seconds, and never recorded, saved or sent anywhere."),
    ("How do I turn on “Hey Zen”?", "Zen offers it once after you've used it a little, or turn it on any time in Settings → General → “Hey Zen”. Then say “Hey Zen, what time is it?” in one breath, or say “Hey Zen”, wait for the chime, and ask. It pauses while the screen is locked, while another app is on a call, and when your only mic is Bluetooth headphones; the menu bar says why."),
    ("Zen doesn't hear me.", "Open System Settings → Privacy & Security → Microphone and turn PixelZen on. If a mic is muted or sending silence, Zen switches to the next available one and tells you which mic it's using. Bluetooth headsets work too: Zen switches them to call mode while you talk. Still stuck? Use Report a Problem in Zen's menu."),
    ("Can Zen do something I didn't ask for?", "Zen acts only on what you ask, and stops to ask first before anything risky like deleting, sending or buying. You choose how much it may do on its own in Settings → Privacy."),
    ("How do I move to a new Mac?", 'Open PixelZen on the new Mac and sign in with the same account. If your account\'s Macs are all in use, choose “Move it to this Mac” and Zen leaves the Mac you used longest ago. You can also turn PixelZen off on the old Mac first (Settings → License).'),
]
page("support/index.html", "Support", "Get help with PixelZen: signing in, new Macs, bugs and fixes.", f"""<div class="wrap">
  <div class="help-hero">
    <div><h1>how can zen help?</h1><p>Pick a box. If none fit, a human answers <a href="mailto:hello@pixelzen.app">hello@pixelzen.app</a>, usually within a day.</p></div>
    <img class="zen-pic" src="/assets/zen-listen.svg" alt="">
  </div>
  <div class="help-grid">{"".join(f'<a href="{h}"><article class="card"><div class="ico {bg}">{icon(ic)}</div><h3>{t}</h3><p>{d}</p></article></a>' for h, ic, bg, t, d in HELP)}</div>
  <div class="two-col" style="margin-top:clamp(72px,9vw,120px)">
    <div class="side"><h2>common questions</h2></div>
    {faq(SUPPORT_FAQ)}
  </div>
</div>
""", current="support", canonical="/support/")

# ---------------------------------------------------------------- changelog
def release_html(entry, is_latest):
    day = date.fromisoformat(entry["date"])
    anchor = "v" + entry["version"].replace(".", "-")
    latest = '<span class="release-tag">LATEST</span>' if is_latest else ""
    note = f'<p class="release-note">{escape(entry["note"])}</p>' if entry.get("note") else ""
    changes = "".join(f"<li>{escape(c)}</li>" for c in entry["changes"])
    return f"""  <li class="release" id="{anchor}">
    <div class="release-meta"><a class="release-version" href="#{anchor}">{escape(entry["version"])}</a><time datetime="{entry["date"]}">{day.day} {day.strftime("%b %Y")}</time><span class="release-build">BUILD {entry["build"]}</span>{latest}</div>
    <div class="release-body"><h2>{escape(entry["title"])}</h2>{note}<ul>{changes}</ul></div>
  </li>
"""


page("changelog/index.html", "Changelog", "Every PixelZen release, newest first: what changed and when.", f"""<div class="wrap">
  <div class="page-hero"><h1>what's new in pixelzen</h1><p>Every release, newest first. Zen updates itself: a new version installs while it's quiet, and your settings stay put.</p></div>
  <ol class="changelog">
{"".join(release_html(e, i == 0) for i, e in enumerate(RELEASES))}  </ol>
</div>
""", current="changelog", canonical="/changelog/")

# ---------------------------------------------------------------- roadmap
# The public side of docs/zen/PIXELZEN-ROADMAP.md, in customers' words: a trail map of themed stops, then a row for each
# stop. The page never names a version or a date (the doc keeps those), and keeps internal detail (code, metrics,
# risks, prices being tried) off the page. "version" is only a key: once changelog.json has a release from a stop
# ("1.1" matches 1.1, 1.1.0, 1.1.1 and so on), it turns SHIPPED, Zen walks on to it, and its row links to the changelog.
ROADMAP_UPDATED = date(2026, 12, 6)  # sitemap.xml's lastmod only: the page shows no dates
ROADMAP_TODAY = [
    "Hold Option or say “Hey Zen”, ask out loud, and Zen does the work with the Claude or ChatGPT plan you already pay for.",
    "It hears and speaks on your Mac, even over a playing video, and keeps listening after each reply.",
    "Long jobs run in the background, one memory serves both engines, and anything risky waits for your yes.",
    "It waits using under half a percent of your CPU, updates itself while it's quiet, and leaves nothing running when you quit.",
]
ROADMAP = [
    {"version": "1.1", "slug": "foundation", "icon": "wrench", "theme": "Foundation", "short": "The basics, made airtight.",
     "title": "Zen never lets you down.",
     "lead": "Before anything new, the basics get airtight. Your words land where you meant them, and long jobs survive anything.",
     "items": [
         "Dictation lands in the field you started in, even if you switch apps before Zen finishes. Never in a password field, and never run as a command in a terminal.",
         "Long jobs work on ChatGPT as well as Claude, and survive a quit, a crash or a restart. Zen shows the step it stopped at, with Continue.",
         "Stop means stop. A stopped job can't touch your Mac again until you say so.",
         "When a job needs you for a sign-in, a code or a payment, Zen says so and opens the right place.",
         "Every problem explains itself in one line, with one button: a silent mic, a full disk, a plan limit and when it resets, no internet.",
         "Voice speed from 0.75× to 1.5×, settings by voice (“talk slower”, “use ChatGPT”), and a What's new card after each update.",
         "Made for the new MacBook Pro: Zen grows out of its camera island the way Apple's own island does, never covers the camera, and opens with a tap.",
     ],
     "demo": "Start a long job on ChatGPT, quit PixelZen halfway and open it again. The card says exactly where it stopped. Tap Continue."},
    {"version": "1.2", "slug": "show-me", "icon": "pointer", "theme": "Show me", "short": "Zen points at the exact button.",
     "title": "Ask where something is, and Zen shows you.",
     "lead": "Zen flies out of the notch, points at the exact button, and stays on it as you scroll.",
     "items": [
         "Ask “where is…” or “how do I…” and a ring goes around the real button, switch or menu item, with a short caption. Zen opens the right Settings pane or menu first.",
         "The ring follows the control as you scroll, resize or switch Spaces, and disappears the moment it's gone. Never a stale arrow.",
         "Walkthroughs, step by step. Zen moves on when you've done each step, and picks up where you left off after a detour.",
         "Hover and say “this”, and whatever is under your pointer goes with the request. Or hold Option and circle an area.",
         "“Summarize this” reads the whole document, not just the part on screen.",
         "Password fields and password managers are blacked out in every screenshot Zen takes, and you can name apps Zen should never look at.",
     ],
     "demo": "Ask “Where do I turn on FileVault?” Zen points at the switch in System Settings and stays on it as you scroll."},
    {"version": "1.3", "slug": "write-it", "icon": "pen", "theme": "Write it", "short": "Dictation that never leaves your Mac.",
     "title": "Dictation as fast as typing, that never leaves your Mac.",
     "lead": "Clean, faithful dictation in every app. Offline, and unlimited.",
     "items": [
         "Fillers out, punctuation in, and “Tuesday, no, Wednesday” becomes “Wednesday”. It never adds words you didn't say.",
         "It learns your words. Fix a name once and Zen offers to remember it.",
         "It fits the app: casual in Messages, full sentences in Mail, literal in code editors, one line in terminals.",
         "Say “make it shorter” or “more formal” right after, and Zen rewrites it in place.",
         "“Reply saying I'll be there at 6” drafts a reply from what's on screen. Sending still waits for your yes.",
         "Dictate in about 99 languages, offline, and search everything you dictated this week.",
     ],
     "demo": "On a plane with no internet, dictate a clean Slack reply, fix a name once, and watch Zen get it right the next time."},
    {"version": "1.4", "slug": "hand-it-off", "icon": "case", "theme": "Hand it off", "short": "Jobs that run while you're away.",
     "title": "Give Zen a job, walk away, come back to the result.",
     "lead": "Jobs you keep, with their own names, notes and files, run by Claude Code or Codex on the plan you already have.",
     "items": [
         "“Make me a helper for my invoices” makes a job you keep, with its own name, notes, files and little Zen cloud.",
         "Talk to any of them from anywhere: “how's the research going?”, “tell the invoice helper to check last month too”.",
         "Point one at a project folder and it works there like Claude Code or Codex in a terminal: run the tests, fix the failing one, show the diff.",
         "Web jobs run in Zen's own browser window, never in your tabs, and nothing a page says can give Zen orders.",
         "Zen works in apps without taking your mouse wherever it can. If it needs the pointer, move it, talk or press Esc and it's yours again.",
         "Ask both: the same question goes to Claude and ChatGPT at once, and the answers show side by side.",
     ],
     "demo": "“Make me a helper that files my invoices.” A week later it has filed 30, asked you twice, and never touched your open tabs."},
    {"version": "1.5", "slug": "connected", "icon": "calendar", "theme": "Your Mac, connected",
     "short": "Calendar, mail and notes. No sign-in.",
     "title": "Your calendar, mail and notes, with no sign-in.",
     "lead": "Zen works with the accounts your Mac already has, and does things on a schedule or when something happens.",
     "items": [
         "Calendar, Reminders, Contacts, Mail, Notes, files and Photos, through the accounts already on your Mac. No new sign-ins.",
         "“What's my next meeting?” and “add milk to groceries” are answered on your Mac in under half a second, even offline.",
         "Routines that start on a clock or when something happens: your Mac wakes, an app opens, a file lands in a folder, a meeting is about to start.",
         "Zen in Shortcuts and Spotlight, and your own shortcuts run by name.",
         "One-click connectors for GitHub, Linear, Notion, Slack, Google Drive and more, on both engines.",
         "A morning brief you can turn on: today's meetings, important mail, what's due and the weather.",
     ],
     "demo": "“When Zoom starts, turn on Do Not Disturb and open my meeting notes.” Then “What's my next meeting?”, answered in half a second with Wi-Fi off."},
    {"version": "1.6", "slug": "private", "icon": "lock", "theme": "Private, offline, instant",
     "short": "Keeps going with no internet.",
     "title": "See everything Zen shared. Keep going with no internet.",
     "lead": "Privacy you can check, a small brain of its own for when you're offline, and faster answers.",
     "items": [
         "A privacy ledger: every screenshot, file and page Zen sent to Claude or ChatGPT, by thread, with thumbnails. Delete Zen's copies any time.",
         "Private apps: add your banking or health apps, and Zen blacks them out of every screenshot.",
         "Offline Zen: with no internet, Zen still changes settings, answers from your calendar, cleans up dictation and summarizes files on your Mac.",
         "If Claude or ChatGPT hits a limit or goes down, Zen offers the other one for that request. It never switches on its own unless you turn that on.",
         "Faster replies: Zen starts working before you finish talking, and quick questions go to the fastest model on your plan.",
     ],
     "demo": "Turn Wi-Fi off. Zen still sets timers, answers from your calendar and summarizes a PDF. Then open the ledger and see every screenshot that went to ChatGPT this week."},
    {"version": "1.7", "slug": "your-language", "icon": "globe", "theme": "Your language", "short": "Zen speaks your language.",
     "title": "Talk to Zen in your language.",
     "lead": "Heard and spoken on your Mac, in a voice that sounds like it's from there.",
     "items": [
         "Talk to Zen in the languages you dictate in. It picks up which one you're speaking on each turn.",
         "Natural voices in Spanish, French, Hindi, Italian, Japanese, Brazilian Portuguese and Mandarin first, then more.",
         "Indian English and Hinglish, done properly, with Indian names spelled right.",
         "PixelZen itself in 8 languages, including Hindi, Spanish, German, French and Japanese.",
         "Only tested languages get listed, so if Zen says it speaks yours, it does.",
         "The next macOS, supported on day one.",
     ],
     "demo": "A conversation in Hindi with some English mixed in, answered in a natural Hindi voice, all on your Mac."},
    {"version": "1.8", "slug": "teach", "icon": "board", "theme": "Explain and teach", "short": "Drawings, lessons and playbooks.",
     "title": "Zen explains with drawings, and teaches you any app.",
     "lead": "Sketches on your real screen, lessons that check your work, and know-how you keep as files.",
     "items": [
         "Arrows, labels and simple diagrams drawn on your screen, right next to what they explain, and gone when the answer ends.",
         "Say “teach me…” for a short lesson. Zen asks you to try each part, checks your work, and remembers how far you got.",
         "Playbooks: say “save what we just did as a playbook” and Zen writes down the steps that worked. Edit them, and share them as files.",
         "Built-in guides for 30 Mac apps, from System Settings and Keynote to Final Cut Pro, Figma and Xcode.",
         "Learner and family settings: read-only, a calmer voice and no purchases, for a shared Mac or a student's.",
     ],
     "demo": "“Teach me color grading in DaVinci Resolve.” Zen points, sketches the idea beside the panel, asks you to try it, and checks."},
    {"version": "2.0", "slug": "further-out", "icon": "flag", "theme": "Further out", "exploring": True,
     "short": "Suggestions, notes, all your Macs.",
     "title": "Zen suggests, takes notes, and follows you between Macs.",
     "lead": "Bigger ideas, further down the road. Each one ships only when it's good enough.",
     "items": [
         "Suggestions, only if you want them: at most three a day, from sources you switch on, made on your Mac, each with its reason.",
         "Meeting notes made on your Mac: who said what, a summary and action items. Always started by you, always visible.",
         "Your memory, playbooks and settings in step across your own Macs, encrypted with a key only they hold.",
         "Tools for teams and IT: installs for managed Macs, settings an admin can set, shared playbooks.",
         "Full voice control of the Mac, for people who find the mouse and keyboard hard.",
         "A fresher look, and new moods for Zen.",
     ]},
]
PROMISES = [
    ("lock", "bg-mint", "Your voice stays on your Mac", "Zen hears and speaks on the Mac itself. Memory and chats live in a folder you own."),
    ("plug", "bg-amber", "No meters", "Zen runs on the Claude or ChatGPT plan you already have, so there are no credits and no usage meters."),
    ("eye", "bg-sky", "Never watches", "No background screen capture and no activity tracking, ever. Zen looks only when you ask."),
    ("check", "bg-pink", "Asks first", "By default, sending, deleting or buying waits for your yes."),
    ("layers", "bg-mint", "Free, all of it", "Nothing on this page will sit behind a price. The code is open too."),
    ("mac", "bg-amber", "Light on your Mac", "Zen waits using under half a percent of your CPU, and nothing animates out of sight."),
]


# The stops' icons, on the same 8×8 grid as ICONS.
ICONS.update({name: f'<path d="{px_path(rows)}"/>' for name, rows in {
    "pointer": ["#.......", "##......", "###.....", "####....", "#####...", "###.....", "..##....", "...##..."],
    "pen": ["......##", ".....###", "....###.", "...###..", "..###...", ".###....", ".##.....", "#......."],
    "case": ["........", "..####..", "..#..#..", "########", "########", "###..###", "########", "########"],
    "calendar": [".#....#.", "########", "########", "#......#", "#.#.#..#", "#......#", "#.#.##.#", "########"],
    "globe": ["..####..", ".#.##.#.", "#..##..#", "########", "#..##..#", "#..##..#", ".#.##.#.", "..####.."],
    "board": ["########", "#......#", "#.##...#", "#...##.#", "#......#", "########", ".#....#.", "#......#"],
    "flag": ["##......", "####....", "######..", "####....", "##......", "#.......", "#.......", "###....."],
}.items()})

# The map's scenery: ASCII pixel art, one character per colour.
MAP_COLORS = {"#": "#000", "g": "#46E0A0", "d": "#22A56C", "w": "#FFF", "c": "#E6E6E0", "e": "#CACAC2",
              "s": "#8FD8FF", "a": "#FFB224"}
PINE = ["....#....", "...#g#...", "..#ggd#..", "...#d#...", "..#ggd#..", ".#gggdd#.", "..#ggd#..", ".#gggdd#.",
        "#ggggddd#", ".#######.", "....#....", "....#...."]
BUSH = ["..####..", ".#gggg#.", "#gggggd#", "#ggggdd#", ".#gddd#.", "..####..", "...##...", "...##..."]
POND = ["....############....", "..##ssssssssssss##..", ".#sssswwwwssssssss#.", "#ssssssssssswwwssss#",
        ".#sswwwsssssssssss#.", "..##ssssssssssss##..", "....############...."]
NORTH = ["....#....", "...#a#...", "..#aaa#..", ".#aaaaa#.", "#aaaaaaa#", "####a####", "...#a#...", "...#a#...",
         "...#a#...", "...###..."]


def mountain(h, snow=3):
    """A pixel mountain h cells tall, steeper than 45°, with a snowcap and its shady side on the right."""
    half = [int(r * .72 + .5) for r in range(h)]
    rows = []
    for r, w in enumerate(half):
        row = ""
        for d in range(-half[-1], half[-1] + 1):
            row += ("." if abs(d) > w else "#" if abs(d) == w else "w" if r < snow or (r == snow and d % 2 == 0)
                    else "e" if d > 0 else "c")
        rows.append(row)
    return rows + ["#" * (2 * half[-1] + 1)]


def sprite(rows, x, y, size):
    return "".join(f'<path fill="{fill}" d="{px_path(rows, ch, size, x, y)}"/>'
                   for ch, fill in MAP_COLORS.items() if any(ch in r for r in rows))


# Two layouts, both drawn here so CSS only switches between them: wide (two rows of stops, the second walked back
# from the right), which scales as a whole, and tall (one column swinging left and right, below 900px), which keeps
# TALL_STEP px between stops at any width so labels never meet the road. Scenery fills the wide map's middle band.
WIDE_W, WIDE_H, ROW_Y = 1040, 548, (186, 392)
TALL_W, TALL_X, TALL_TOP, TALL_STEP = 390, (84, 306), 84, 132
WIDE_DECOR = ('<g shape-rendering="crispEdges">'
              + sprite(mountain(6), 182, 298, 6) + sprite(mountain(8), 128, 286, 6) + sprite(mountain(12), 40, 262, 6)
              + sprite(PINE, 268, 262, 5) + sprite(PINE, 314, 282, 5) + sprite(BUSH, 360, 302, 5)
              + sprite(POND, 446, 280, 6)
              + sprite(PINE, 616, 266, 5) + sprite(BUSH, 662, 298, 5) + sprite(PINE, 704, 280, 5)
              + sprite(NORTH, 852, 276, 6) + '</g><text class="rm-n" x="879" y="266" text-anchor="middle">N</text>')

STOPS = [{"slug": "now", "icon": "mac", "theme": "Today", "short": "Say it. Zen does it.", "title": "Say it. Zen does it.",
          "items": ROADMAP_TODAY}] + ROADMAP


def roadmap_shipped(version):
    """The first changelog release from this roadmap stop, or None."""
    hits = [e for e in RELEASES if e["version"] == version or e["version"].startswith(version + ".")]
    return min(hits, key=lambda e: e["build"]) if hits else None


SHIPPED = [None] + [roadmap_shipped(r["version"]) for r in ROADMAP]
HERE = max((i for i, s in enumerate(SHIPPED) if s), default=0)  # the stop Zen stands on
NEXT = next((i for i in range(1, len(STOPS)) if not SHIPPED[i]), None)


def stop_state(i):
    if i == HERE:
        return "here", "YOU ARE HERE"
    if i == 0 or SHIPPED[i]:
        return "shipped", "SHIPPED"
    if i == NEXT:
        return "next", "UP NEXT"
    return ("exploring", "EXPLORING") if STOPS[i].get("exploring") else ("planned", "PLANNED")


def stop_name(i):
    return "The start" if i == 0 and HERE else STOPS[i]["theme"]


def wide_points(n):
    per = (n + 1) // 2
    xs = [WIDE_W / per * (k + .5) for k in range(per)]
    return [(x, ROW_Y[0]) for x in xs] + [(x, ROW_Y[1]) for x in reversed(xs)][:n - per]


def tall_points(n):
    return [(TALL_X[i % 2], TALL_TOP + i * TALL_STEP) for i in range(n)]


def num(v):
    return f"{v:.1f}".rstrip("0").rstrip(".")


def wide_legs(pts):
    """Each leg bows into the middle band, then gently back out; the turn swings out past the last stop of row one."""
    per, legs = (len(pts) + 1) // 2, []
    for i, ((x0, y0), (x1, y1)) in enumerate(zip(pts, pts[1:])):
        if y0 != y1:
            legs.append(f"M{num(x0)} {y0}C{num(x0 + 92)} {y0} {num(x1 + 92)} {y1} {num(x1)} {y1}")
            continue
        k = i if i < per else i - per
        bend = (26 if k % 2 == 0 else -14) * (1 if y0 == ROW_Y[0] else -1)
        legs.append(f"M{num(x0)} {y0}C{num(x0 + (x1 - x0) / 3)} {y0 + bend} {num(x1 - (x1 - x0) / 3)} {y1 + bend} "
                    f"{num(x1)} {y1}")
    return legs


def tall_legs(pts):
    return [f"M{x0} {y0}C{x0} {num(y0 + .75 * (y1 - y0))} {x1} {num(y1 - .75 * (y1 - y0))} {x1} {y1}"
            for (x0, y0), (x1, y1) in zip(pts, pts[1:])]


def road(legs):
    """The trail: an edge, a surface and a dashed centre line, each a layer so the legs join cleanly. Walked legs
    (up to the stop Zen stands on) turn mint and solid."""
    def layer(name):
        return f'<g class="{name}">' + "".join(f'<path class="{"done" if i < HERE else "todo"}" d="{d}"/>'
                                               for i, d in enumerate(legs)) + "</g>"
    return f'<g class="rm-road">{layer("edge")}{layer("surface")}{layer("line")}</g>'


def pct(v, whole):
    return num(v / whole * 100) + "%"


def map_stop(i, wide, tall, tall_h):
    s = STOPS[i]
    status, label = stop_state(i)
    (x, y), (tx, ty) = wide[i], tall[i]
    sides = ("up" if i < (len(STOPS) + 1) // 2 else "down") + (" l" if i % 2 == 0 else " r")
    mark = ('<span class="rm-zen"><img src="/assets/zen.svg" alt="" width="90" height="90"></span>' if status == "here"
            else f'<span class="rm-tile">{icon(s["icon"])}</span>')
    pill = (f'<span class="rm-pill {status}">{label}</span>' if status != "planned"
            else '<span class="rm-sr">Planned: </span>')
    return (f'<li class="rm-stop {status} {sides}" style="--x:{pct(x, WIDE_W)};--y:{pct(y, WIDE_H)};'
            f'--tx:{pct(tx, TALL_W)};--ty:{pct(ty, tall_h)}"><a href="#{s["slug"]}">{mark}<span class="rm-label">{pill}'
            f'<b class="rm-name">{escape(stop_name(i))}</b><span class="rm-short">{escape(s["short"])}</span></span></a></li>')


def roadmap_map():
    n = len(STOPS)
    wide, tall = wide_points(n), tall_points(n)
    tall_h = tall[-1][1] + TALL_TOP
    stops = "\n    ".join(map_stop(i, wide, tall, tall_h) for i in range(n))
    return f"""<div class="rm-world" id="map" style="--wide:{WIDE_W} / {WIDE_H};--tall-h:{tall_h}px">
    <svg class="rm-land wide" viewBox="0 0 {WIDE_W} {WIDE_H}" aria-hidden="true" focusable="false">{WIDE_DECOR}{road(wide_legs(wide))}</svg>
    <svg class="rm-land tall" viewBox="0 0 {TALL_W} {tall_h}" preserveAspectRatio="none" aria-hidden="true" focusable="false">{road(tall_legs(tall))}</svg>
    <ol class="rm-stops" aria-label="The road ahead">
    {stops}
    </ol>
  </div>"""


def anchor_of(version):
    return "v" + version.replace(".", "-")


def roadmap_row(i):
    s = STOPS[i]
    status, label = stop_state(i)
    ship = SHIPPED[i]
    badge = ('<img class="rm-badge-zen" src="/assets/zen.svg" alt="" width="84" height="84">' if status == "here"
             else f'<span class="rm-badge {status}">{icon(s["icon"])}</span>')
    lead = f'<p class="rm-lead">{escape(s["lead"])}</p>' if s.get("lead") else ""
    demo = f'<p class="rm-demo"><b>PICTURE THIS</b>{escape(s["demo"])}</p>' if s.get("demo") else ""
    more = ('<a class="rm-more" href="/changelog/">Every release so far →</a>' if i == 0 else
            f'<a class="rm-more" href="/changelog/#{anchor_of(ship["version"])}">See what shipped →</a>' if ship else "")
    items = "".join(f"<li>{escape(x)}</li>" for x in s["items"])
    return f"""      <li class="release" id="{s["slug"]}">
        <div class="release-meta">{badge}<a class="rm-place" href="#{s["slug"]}">{escape(stop_name(i))}</a><span class="release-tag {status}">{label}</span></div>
        <div class="release-body"><h2>{escape(s["title"])}</h2>{lead}<ul>{items}</ul>{demo}{more}</div>
      </li>
"""


WORDS = "zero one two three four five six seven eight nine ten eleven twelve".split()
AHEAD = sum(1 for i in range(1, len(STOPS)) if not SHIPPED[i])
AHEAD_TEXT = (WORDS[AHEAD] if AHEAD < len(WORDS) else str(AHEAD)).capitalize() + (" stops" if AHEAD != 1 else " stop")
LEGEND = ('<ul class="rm-legend" aria-label="Map key"><li><img src="/assets/zen.svg" alt="" width="30" height="30">You are here</li>'
          + ('<li><i class="shipped"></i>Shipped</li>' if HERE else "")
          + '<li><i class="next"></i>Up next</li><li><i></i>Planned</li><li><i class="exploring"></i>Exploring</li></ul>')
page("roadmap/index.html", "Roadmap", "What's next for PixelZen, stop by stop: Zen pointing at the exact button, private dictation, jobs that run while you're away, offline answers and your own language.", f"""<section class="page-hero" aria-labelledby="rm-title">
  <h1 id="rm-title">where zen is going</h1>
  <p>{AHEAD_TEXT} ahead, one theme at a time. Everyone gets every feature, and each update installs itself while Zen is quiet.</p>
  <ul class="fine"><li>PICK A STOP TO SEE WHAT'S THERE</li><li>THE ROUTE CAN CHANGE</li></ul>
  {roadmap_map()}
  {LEGEND}
</section>
<section class="section" style="padding-top:0" aria-label="Stops">
  <div class="wrap">
    <ol class="changelog roadmap">
{"".join(roadmap_row(i) for i in range(len(STOPS)))}    </ol>
  </div>
</section>
<section class="section chalk" aria-labelledby="keep-title">
  <div class="wrap">
    <div class="section-head"><h2 id="keep-title">new tricks, same zen</h2><p>Whatever ships next, these stay true.</p></div>
    <div class="features">{"".join(f'<article class="card reveal"><div class="ico {bg}">{icon(ic)}</div><h3>{t}</h3><p>{d}</p></article>' for ic, bg, t, d in PROMISES)}</div>
  </div>
</section>
<section class="section" aria-labelledby="idea-title">
  <div class="wrap">
    <div class="section-head" style="margin-bottom:0">
      <h2 id="idea-title">what should zen learn next?</h2>
      <p>Tell us what you'd hand to Zen. A person reads every email, and the best ideas end up on this page.</p>
      <div class="cta"><a class="btn btn-blue" href="mailto:hello@pixelzen.app?subject=An%20idea%20for%20Zen">EMAIL AN IDEA</a><a class="btn" href="/changelog/">SEE WHAT SHIPPED</a></div>
    </div>
  </div>
</section>
""", current="roadmap", full=True, canonical="/roadmap/")

for code, title, line in (("404", "Not found", "Zen looked everywhere. This page isn't here."), ("500", "Something broke", "Something broke on our side. Zen is on it.")):
    face = "/assets/zen-listen.svg" if code == "404" else "/assets/zen.svg"
    page(f"{code}.html", title, title + ".", f"""<div class="page-narrow" style="text-align:center;padding-top:clamp(48px,7vw,88px)">
  <img src="{face}" alt="" width="160" height="160" style="margin:0 auto 24px;animation:bob 3.6s ease-in-out infinite">
  <p class="eyebrow">{code}</p><h1 style="margin:12px 0 28px">{line}</h1>
  <a class="btn btn-blue" href="/">BACK HOME</a>
</div>
""", noindex=True)

ORDER = ["/", "/github/", "/install/", "/support/", "/changelog/", "/roadmap/", "/privacy/", "/terms/"]
urls = sorted(set(SITEMAP), key=lambda u: ORDER.index(u) if u in ORDER else len(ORDER))
LASTMOD = {"/": RELEASES[0]["date"], "/changelog/": RELEASES[0]["date"],
           "/roadmap/": max(RELEASES[0]["date"], ROADMAP_UPDATED.isoformat())}
(PUBLIC / "sitemap.xml").write_text('<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'
                                    + "".join(f"  <url><loc>{SITE}{u}</loc>"
                                              + (f"<lastmod>{LASTMOD[u]}</lastmod>" if u in LASTMOD else "")
                                              + "</url>\n" for u in urls) + "</urlset>\n")
(PUBLIC / "robots.txt").write_text(f"User-agent: *\nAllow: /\nDisallow: /api/\nDisallow: /account/\nDisallow: /signin/\nDisallow: /welcome/\n\nSitemap: {SITE}/sitemap.xml\n")

print("pages written")
