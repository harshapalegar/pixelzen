#!/usr/bin/env python3
"""Render every state of the ?demo pill UI in headless Chromium and check idle telemetry."""

import functools
import http.server
import json
import os
import pathlib
import socketserver
import sys
import threading
import time

from playwright.sync_api import sync_playwright

SPIKE_DIR = pathlib.Path(__file__).resolve().parent.parent
DIST_DIR = SPIKE_DIR / "dist"
SHOTS_DIR = SPIKE_DIR / "shots"

# 12 focused PNGs covering every pill state, all 9 Zen moods, and the ?demo harness.
CAPTURES = [
    ("resting", "?demo&state=resting&frozen=1.4&hudonly=1", (560, 140)),
    ("peek", "?demo&state=peek&frozen=1.4&hudonly=1", (560, 140)),
    ("listening", "?demo&state=listening&frozen=1.4&hudonly=1", (560, 220)),
    ("working", "?demo&state=working&frozen=1.4&hudonly=1", (560, 210)),
    ("confirm", "?demo&state=confirm&frozen=1.4&hudonly=1", (560, 290)),
    ("reply", "?demo&state=reply&frozen=1.4&hudonly=1", (560, 280)),
    ("reply-scroll", "?demo&state=reply-long&frozen=1.4&hudonly=1", (560, 440)),
    ("notice", "?demo&state=notice&frozen=1.4&hudonly=1", (560, 140)),
    ("error", "?demo&state=error&frozen=1.4&hudonly=1", (560, 170)),
    ("typing", "?demo&state=typing&frozen=1.4&hudonly=1", (560, 190)),
    ("moods", "?demo&state=resting&frozen=1.4&hudonly=1&gallery=1", (760, 200)),
    ("demo-light", "?demo&state=listening&frozen=1.4&bg=light", (900, 430)),
]


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format, *args):
        pass


def start_server(directory: pathlib.Path):
    handler = functools.partial(QuietHandler, directory=str(directory))
    httpd = socketserver.TCPServer(("127.0.0.1", 0), handler)
    port = httpd.server_address[1]
    thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    thread.start()
    return httpd, port


def find_headless_shell() -> str | None:
    """Locate an already-installed Playwright chrome-headless-shell binary if default revision mismatches."""
    cache_roots = [
        pathlib.Path.home() / "Library" / "Caches" / "ms-playwright",
        pathlib.Path.home() / ".cache" / "ms-playwright",
    ]
    for root in cache_roots:
        if not root.exists():
            continue
        candidates = sorted(root.glob("chromium_headless_shell-*/**/chrome-headless-shell"), reverse=True)
        for cand in candidates:
            if cand.is_file() and os.access(cand, os.X_OK):
                return str(cand)
    return None


def main() -> int:
    if not DIST_DIR.exists():
        print(f"dist directory missing: {DIST_DIR}", file=sys.stderr)
        return 1

    SHOTS_DIR.mkdir(parents=True, exist_ok=True)
    httpd, port = start_server(DIST_DIR)
    base_url = f"http://127.0.0.1:{port}/index.html"

    try:
        with sync_playwright() as p:
            exe = find_headless_shell()
            launch_kwargs = {"headless": True}
            if exe:
                launch_kwargs["executable_path"] = exe
            browser = p.chromium.launch(**launch_kwargs)
            context = browser.new_context(device_scale_factor=1)
            page = context.new_page()

            for name, query, (vw, vh) in CAPTURES:
                page.set_viewport_size({"width": vw, "height": vh})
                page.goto(base_url + query, wait_until="networkidle")
                page.evaluate("() => document.fonts.ready")
                # Allow 2 animation frames for layout and canvas draw
                page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))")
                out = SHOTS_DIR / f"{name}.png"
                page.screenshot(path=str(out))
                size_kb = out.stat().st_size / 1024.0
                print(f"shot {name:14s} {vw}x{vh} -> {out.name} ({size_kb:.1f} KB)")

            # Verify live idle cost invariant (unfrozen resting state: 0 frames & 0 timers over 2s)
            page.set_viewport_size({"width": 560, "height": 520})
            page.goto(base_url + "?demo&state=resting&hudonly=1", wait_until="networkidle")
            page.evaluate("() => document.fonts.ready")
            time.sleep(0.5)
            before = page.evaluate("() => window.__ZEN_PILL__.getIdleTelemetry()")
            time.sleep(2.0)
            after = page.evaluate("() => window.__ZEN_PILL__.getIdleTelemetry()")
            idle_delta = after["frames_rendered"] - before["frames_rendered"]
            print(
                "idle check:",
                json.dumps(
                    {
                        "before": before,
                        "after": after,
                        "frames_delta_2s": idle_delta,
                    }
                ),
            )

            # Verify spring transition from resting -> listening -> resting settles back to 0 active rAF
            page.evaluate("() => window.__ZEN_PILL__.applyPreset('listening')")
            time.sleep(0.25)
            during_listen = page.evaluate("() => window.__ZEN_PILL__.getIdleTelemetry()")
            page.evaluate("() => window.__ZEN_PILL__.applyPreset('resting')")
            time.sleep(0.9)
            settled_before = page.evaluate("() => window.__ZEN_PILL__.getIdleTelemetry()")
            time.sleep(1.5)
            settled_after = page.evaluate("() => window.__ZEN_PILL__.getIdleTelemetry()")
            print(
                "return-to-rest check:",
                json.dumps(
                    {
                        "during_listen": during_listen,
                        "settled_before": settled_before,
                        "settled_after": settled_after,
                        "frames_delta_1_5s": settled_after["frames_rendered"] - settled_before["frames_rendered"],
                    }
                ),
            )

            browser.close()
    finally:
        httpd.shutdown()

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
