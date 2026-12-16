# Zen draws: the screen canvas, sketches and the ⌥⌃ brush

A plan, not built yet. Two features on one drawing engine:

1. **Zen draws to explain.** Zen flies out of the notch and draws on your real screen while it talks: it circles the
   panel, draws an arrow to the next one, underlines a setting, writes a short label. The drawings sit on the
   controls they're about and follow them as you scroll.
2. **You brush to show.** Hold **⌥⌃** and the pointer becomes a brush: a stroke of light follows it and fades behind
   it, leaving nothing on screen. It's for pointing things out to people watching (a call, a recording, a demo). Loop
   around something and the loop turns into a clean ring on that control for a moment.

Pulled forward from roadmap phase 8 ("Sketches on your screen"). Lessons, playbooks and app guides stay in phase 8.

## What's out there, and how Zen goes further

The rival in PRODUCT-ROADMAP.md draws on the screen while it talks: circles, points and hand-drawn ("Excalidraw-style")
sketches, arrows and lines that only learned to follow scrolling in its latest version (and not a sidebar's scroll), and
drawings kept in the chat to replay. Its older notes mention "Ctrl + Option to draw on your screen", "a little trail of
paint" and highlights that disappear after 2 seconds. Its overlays used to black out shared windows.

Zen goes further:

| | The rival | Zen |
| --- | --- | --- |
| Where drawings sit | Screen positions, scroll-following added late | Tied to the control itself through accessibility, from day one: scroll, resize, move window, Space change, covered, gone (the 1.2 ring tracker) |
| Where there's no control | Not described | The 1.2.1 patch tracker: the drawing follows the picture (Figma canvas, a photo, a video) |
| Timing | Drawn while it talks | Each stroke starts on the word it belongs to ("this panel…" circles as "this" is said) |
| Who draws | Shapes appear | Zen is the pen: it flies out of the notch and its pixel body leads each stroke |
| Your own pointing | Hold-to-draw marks | A brush that leaves nothing behind, with gestures that snap to real controls (loop → ring, stroke under → underline, flick → arrow), a dwell spotlight, and Zen watching from the notch |
| Screen sharing | Overlays blacked out shared windows | Brush strokes are meant to be seen: visible in calls and recordings, never in Zen's own screenshots. Zen's sketches follow a setting |
| Replay | In the chat | In the thread, over the screenshot it was drawn on |

## The engine: `ScreenCanvas`

One drawing layer for everything Zen puts on screen: rings (1.2), sketches and the brush.

- **One click-through panel per display**, at the level the ring uses, full-screen-Space aware (the
  [overlay panel](../../src/swift/notch/overlay-panel.swift) fix), made only while something is drawn and closed
  after. No timer and no panel when idle: 0% CPU.
- **Layers** with their own capture rule: `ring` (hidden from captures, as now), `sketch` (setting: hidden or shown in
  screen sharing, default hidden), `brush` (shown in sharing and recordings, setting to hide). Zen's own screenshots
  never include any of them: display captures already leave out every PixelZen window
  (`SCContentFilter(display:excludingApplications:)` in computer-control.swift), so `sharingType` only decides what
  other apps (Zoom, Meet, QuickTime, ⇧⌘5) see.
- **Rendering:** Core Animation shape layers (strokes as `CAShapeLayer` paths revealed with `strokeEnd`, so drawing is
  GPU work), display-linked at the screen's rate (120 Hz on ProMotion) only while something animates.
- **Styles:** *Ink* (a soft hand-drawn line with seeded wobble, never the same twice but stable while it follows),
  *Pixel* (snapped to a 2 pt grid with stepped corners, Zen's own look). Colours from Zen's palette, with a dark
  outline so a stroke reads on light and dark screens (the ring's rule).
- **Anchors** (the part that makes it PixelZen): every shape is attached to an anchor, not a screen point:
  an accessibility element (`RingTracker`'s reader, shared by every shape on the same window, one timer for all),
  a patch of a window (the 1.2.1 `PatchTracker`), a window corner, or the screen. A shape moves with its anchor,
  hides while it's covered or on another Space, and fades when it's gone. Shapes between two anchors (an arrow from
  this control to that one) re-route as either moves.
- **Accessibility:** with Reduce Motion, shapes fade in whole and Zen doesn't fly; VoiceOver hears each label and a
  one-line description per sketch ("Arrow from Inspector to Timeline").

## 1. Zen draws to explain

**The tool.** `sketch` for both engines, next to `point_at`:

```
sketch({
  shapes: [
    { shape: "circle",    target: { element: 12 },             say: 0 },
    { shape: "arrow",     from: { element: 12 }, to: { element: 31 }, say: 1 },
    { shape: "label",     target: { element: 31 }, text: "Colour wheels", say: 1 },
    { shape: "underline", target: { coordinate: [812, 440] },  say: 2 },
  ],
  caption: "How a grade flows through the nodes",
})
```

- Shapes: `circle` (an ellipse around the target, never on it), `box`, `underline`, `highlight` (a translucent marker
  stroke), `arrow` (curved, avoiding the targets), `bracket` (groups a column of controls), `number` (1, 2, 3 badges
  for an order), `label` (short text with a leader line), `path` (a freehand line through points, for a gesture
  like "drag from here to here"), `card` (a small explanation card beside the target: a title and two lines).
- Targets: `element` (a mark number from `ui_elements`), `coordinate` (from the latest screenshot), or `region` (a
  rectangle of it). The same checks as `point_at`: an unknown number gets "list again", never a guess.
- At most 8 shapes on screen at once; a new sketch replaces the last one unless it says `add: true`.

**Timing with the voice.** Each shape has `say`, the index of the reply sentence it belongs to. The brain already
streams sentences (`speak`, with `seq`); the app starts a shape's stroke when its sentence starts playing, and within
it on the first of "this", "here", "these" or the label's own words when the voice gives word times. Without a
voice (silent mode), shapes draw one after another at a reading pace.

**Zen is the pen.** Zen flies out of the notch (the 1.2 flight) to the first stroke's start and rides the stroke's
head while it draws: about 350 ms for a circle, 250 ms for an underline, 400 ms for an arrow, eased. Between shapes it
hops to the next start. When the reply ends it flies home; the drawings stay until they're done with.

**How long drawings stay.** Until 4 s after the reply ends, or longer if you're still looking at them (the pointer
over one keeps it), and they go at once on Esc, a new request, a click on the anchor's window outside them, or
"thanks". "Leave it up" keeps them until Esc. They fade out in 300 ms, last-drawn first.

**Kept in the thread.** Each sketch is saved with the screenshot it was drawn over (JPEG, redacted as all
screenshots are) in the thread; the Threads window replays it (strokes drawing over the picture). Listed in "Sent from
this thread" only if a screenshot was actually sent to the engine.

**What the engines are told.** One paragraph in the tool's description: draw only to explain something on screen,
at most a few shapes, always tie a shape to the sentence that talks about it, prefer `point_at` for "where is". Both
engines get the same tool (Claude through MCP, ChatGPT through the Codex dynamic tool), as `point_at` does.

**Just show me.** Drawing changes nothing, so it's allowed in Read-only, like `point_at`.

## 2. You brush to show: hold ⌥⌃

**The chord.** The talk key + ⌃ (⌥⌃ by default), handled like ⌥⌘ in `DictationKeyRouter`: a fourth
`DictationIntent`, `.brush`.

- Either order within 0.3 s. The brush appears after 0.2 s with no other key, so ⌃⌥ shortcuts (window managers'
  ⌃⌥←/→, ⌃⌥⌘ combos, ⌃⌥ in Terminal) never flash it.
- **Any other key cancels it** and goes to the app as normal. Zen listens to keys, never eats them.
- Clicks pass through (⌃-click stays a right-click). A click while brushing shows a small ripple.
- ⌥ held for talk with words already heard: adding ⌃ does nothing (you keep talking). Before any words: it becomes
  the brush and the listen is dropped quietly, as dictation's upgrade works.
- **The brush never listens.** It's for showing people, so the microphone stays off. (Show Zen, ⌥⌘, is the one that
  listens while you point.)
- Double-tap ⌥⌃ locks it on for a presentation: the brush stays until ⌥⌃ again or Esc.
- Settings → Keyboard: "Brush with ⌥⌃" (on by default), style (Ink, Pixel, Neon), colour (Zen's palette), "Show in
  screen sharing and recordings" (on), "Dim the rest of the screen while I rest on something" (off).

**How it looks.**

- **The stroke:** a ribbon that follows the pointer at the screen's refresh rate. Width follows speed like a real
  brush: slow is wide (about 14 pt), fast is thin (about 4 pt), with a tapered tail and soft bristle edges. Each
  point fades over 0.7 s, so a fast sweep leaves a short comet and a slow one a short thick stroke. Nothing stays.
- **The tip:** a small soft glow at the pointer while the chord is held, so people watching can find the pointer
  even when it stops.
- **Rest to spotlight:** hold still for 0.4 s over something and a soft ring blooms around the control under the
  pointer (accessibility: the control's exact frame; nothing there, a circle). With dimming on, the rest of the
  screen darkens slightly until you move.
- **Gestures that snap:**
  - a rough loop around something → a clean ring around the control inside it, drawn over the loop, which stays
    2 s and follows the control if the page scrolls;
  - a stroke under a line of text or a control → a clean underline on it;
  - a quick straight flick ending on something → an arrow to it.
  With no control there, the gesture keeps its own shape, smoothed, and fades.
- **Zen watches:** Zen peeks out of the notch with a watching face while you brush, and tucks back in when you let go.
- Reduce Motion: no trail. A steady highlight circle follows the pointer, and gestures still snap.

**Not flames.** The brush is ink or light, never fire (the ⌥⌘ flames were turned down).

**Recognising the gestures** (pure, testable): resample the stroke to evenly spaced points; a loop is a path whose
end comes back within 20% of its size to its start and turns through more than 300°; an underline is a nearly
horizontal stroke (within 12°) under the bottom of an element; an arrow is a straight fast stroke (over 800 pt/s)
whose end rests on an element. The element comes from the samples Show Zen already takes (`PointerTrail`, every
50 ms, the element under the pointer).

## Packages, who builds what

| # | Package | Builder |
| --- | --- | --- |
| K | `ScreenCanvas`: per-display panels, layers and capture rules, Core Animation renderer, Ink and Pixel strokes, anchors shared with `RingTracker` and `PatchTracker`; rings moved onto it | Claude |
| B1 | The ⌥⌃ chord in `DictationKeyRouter`: `.brush`, order rules, cancel on any key, upgrade from a talk hold, double-tap lock, Settings → Keyboard | ChatGPT |
| B2 | The brush: ribbon, speed-to-width, fade, tip, ripple, dwell spotlight and dimming, Reduce Motion | Gemini |
| B3 | Gesture recognition (loop, underline, flick) and snapping to controls | ChatGPT |
| S1 | `sketch` tool for both engines: schema, checks, the tool text, trust (allowed in Read-only) | Claude (brain) |
| S2 | Shapes and their layout: circle, box, underline, highlight, arrow (routing around targets), bracket, number, label, path, card | Gemini |
| S3 | Timing with the voice (sentence and word times), Zen as the pen, lifetime rules, Esc and "leave it up" | Claude |
| S4 | Kept in the thread and replayed in the Threads window | Gemini |

Order: K first (a week; everything draws on it), then B1–B3 and S1–S2 side by side, then S3 and S4.
The brush (B) can ship on its own as soon as K and B1–B3 pass.

## Done when

- **Brush:** ⌥⌃ never flashes or swallows a ⌃⌥ shortcut (the shortcut matrix: window managers, Terminal, Xcode, VS
  Code); the stroke keeps up at 120 Hz with no visible lag; it shows in a Zoom/Meet screen share, a QuickTime
  recording and ⇧⌘5, and never in Zen's own screenshots; GPU-light (under 8% CPU while brushing, 0% after);
  loops, underlines and flicks snap correctly on 18 of 20 tries on a fixture of controls; nothing is left on screen.
- **Sketches:** 20 explain prompts on each engine produce sketches that are on the right controls (18 of 20) and
  start on the sentence that talks about them; 0 stale drawings across the scroll / resize / move / Space / cover /
  close matrix; nothing on screen 5 s after an answer unless "leave it up"; replays in the thread.
- Reduce Motion, VoiceOver and Esc behave as above; `./test.sh`, the click test and the idle check pass.

## Harnesses

- `Scripts/brush-test.sh`: synthetic ⌥⌃ holds (device bits as in show-test.sh), the shortcut matrix (each ⌃⌥ combo
  goes through and the brush never shows), synthetic pointer paths for loop/underline/flick against a Finder window's
  controls, a capture through ScreenCaptureKit with PixelZen's windows not excluded (what a call sees) showing the
  stroke, and `screencapture` through Zen's own path not showing it, CPU while brushing and after.
- `Scripts/sketch-test.sh`: `sketch` through control-test.sh on System Settings and Finder; shape frames read back
  through a dev hook (`canvasFrames`); the follow matrix; the lifetime rules; replay.

## Building it (started 2026-12-07, branch `zen/sketch`)

The contract is `src/swift/canvas/canvas-contract.swift`: plain data (`CanvasDrawing`, `CanvasStroke`, `CanvasText`)
that every builder produces and only ScreenCanvas renders, plus the seams `SketchLayingOut` (S2),
`BrushRibbonBuilding` (B2), `BrushGestureRecognising` (B3), `BrushChordEvent` (B1) and `CanvasDrawingSurface` (K).

Round 1, side by side:

| Package | Builder | Files |
| --- | --- | --- |
| K: ScreenCanvas, anchors, the brush session (tip, spotlight, wiring) | Claude | `src/swift/canvas/` |
| S1: the `sketch` tool for both engines | Claude | `src/typescript/` |
| B1: the ⌥⌃ chord and Settings → Keyboard | ChatGPT | `src/swift/dictation/`, settings |
| B2 + B3: ribbon geometry, gesture recognition and snapping | ChatGPT | `src/swift/canvas/brush-*.swift` |
| S2: shape layout | Gemini | `src/swift/canvas/sketch-layout.swift` |

Round 2: S3 (timing with the voice, Zen as the pen, lifetime) by Claude, S4 (kept in the thread, replay) by Gemini,
then the harnesses `brush-test.sh` and `sketch-test.sh` and the live pass.

### Status (2026-12-07)

- Round 1 is merged on `zen/sketch`: the canvas, the ⌥⌃ chord, the ribbon, gestures and snaps, and shape layout.
- Round 2 is merged too. Gemini built S1–S4: the `sketch` tool in both engines, `SketchSession` with voice timing,
  the pen's flight, following and lifetime, plus `SketchStore` and replay in the Threads window. Claude reviewed it and
  fixed the replay screenshot, which is now encoded only when a sketch is saved (e9396b5). 1.2.1 is merged in.
- The full suite is green.
- Harnesses: `Scripts/sketch-test.sh` (draw, not captured, follows, Esc, saved, refusals, idle, `--engine` for a real
  reply) and `Scripts/brush-test.sh` (shortcut and key cancels, reveal, shared, loop, underline, flick, lock, CPU,
  idle). Both run over fixture windows of real buttons, so targets have known frames.
- Live pass (2026-12-07, dev build 148, MacBook Air, macOS 26.3, Stage Manager on): all green.
  - `sketch-test`: draw 4 shapes, not captured (0 pixels differ), follows a window move, Esc, saved, refusals, idle
    0.24%.
  - `brush-test`: shortcut and key cancel, reveal, shared (about 18,600 pixels differ), loop to ring, underline,
    flick, lock, CPU 4.1% while brushing, idle 0.24%.
  - `pane-point-test`: Desktop & Dock's Default web browser pop-up by coordinate, by element, and with a sketch.
  - Also passed: `ring-test` (all) and `idle-test` (all).
- Found live and fixed:
  - the ring never showed on a control found by a hit test inside a settings pane (no AX window);
  - unlabelled settings controls were left out of `ui_elements`, so they now take their row's text;
  - early starts were dropped over one-letter misreads, so a request went out twice;
  - brush loops and underlines were missed after a lead-in;
  - harness traps: zsh `$RANDOM` repeats in subshells, and BMP bytes aren't pixels.
- Shipping as 1.3.0 "Zen draws" (build 149) on the user's go-ahead.
