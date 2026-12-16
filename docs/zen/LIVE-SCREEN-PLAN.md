# Live on screen: build plan

Built on 1.4.2 (`zen/sketch` 63eb3a0); shipped in 1.5.0.
Owner's brief (2026-12-16): PixelZen keeps working exactly as it does; it should *look and feel* live while Zen works on the screen.
Headline request: **while Zen works on the screen, the pointer turns into Zen's own pointer and a mini Zen follows it.**

## Red lines (every package)

- How Zen works does not change: the notch and Zen, ⌥ push-to-talk, "Hey Zen", bounded follow-up listening, the
  on-device voice, the brain, Accessibility-first control with on-demand redacted screenshots, trust levels and
  blocking confirm cards. No screen streaming, no always-on mic, no cloud voice, no new models.
- One surface: everything lives in or hangs off the notch. Never a second bar (the scrapped live sessions'
  first complaint). New overlays are click-through, never key, `sharingType = .none`, and Zen's own windows stay out
  of screenshots (`ComputerControl` already excludes the app).
- Nothing listens to or sends more than today. Never test with the real microphone; drive the app with the dev
  hooks (`com.pixelzen.app.say` text, `control`, `setConfig`, `previewHUD`, `windows`, `state`) or fixtures.
- Idle stays idle: no timers or event taps while Zen isn't acting (`Scripts/idle-test.sh`, ≤ 0.5 % CPU).
- No other product's names, icons, colours or setting labels. Zen's own pixel style: `ZenColor.sky` #5CCCF9, lilac #A99BF0,
  blush #FF7FC4, obsidian fills, VT323 headings, `RingRenderer` outline colours.

## P0 — Zen's pointer with a mini Zen (Claude, in the main checkout)

Files: `src/swift/control/zen-pointer.swift` (API below; the overlay), `src/swift/control/system-cursor.swift`
(hide/show the system pointer), tests `tests/swift/zen-pointer-tests.swift`.

API, already on the branch as a no-op so the builders compile against it (`ZenPointer.shared`, any thread):

| Call | Who calls it | What shows |
|---|---|---|
| `begin(owner:)` | `ComputerControl`, before a step that acts (click, drag, scroll, mouse move, key, type, press, type_into, batch) | System pointer hides; Zen's pixel pointer appears where the real one is; mini Zen pops in beside it |
| `moved(to:)` | each posted pointer position (every glide step) | Zen's pointer sits there exactly; mini Zen trails it with a soft lag |
| `pressed(at:)` | after each mouse-down | Pixel ripple at the point, mini Zen squashes |
| `reach(frame:kind:)` | `.press` / `.typeInto` with an on-screen element frame | Zen's pointer glides there on its own (real pointer untouched) and the target gets a 380 ms pixel outline |
| `typing()` | key/type steps | mini Zen bobs as if typing |
| `rest()` | end of every step | after 2.5 s with no new step: pointer glides back to the real pointer, fades, system pointer shows |
| `yield()` | controller, on takeover | system pointer back at once, everything gone |
| `end()` | stop / Esc / quit / turn over | everything off at once |
| `onActiveChange` | controller wires it to the mouse-move watch (P1) | — |

Design: one click-through panel per display, created on first use and kept hidden (alpha 0, ordered out) between
uses; Core Animation layers only (pointer layer moved without animation, mini Zen moved with a 0.22 s ease-out so it
trails, no timers). Pointer sprite: a pixel arrow drawn like `GuideSprite.drawArrow` (obsidian outline, sky→lilac
fill, hotspot at the tip). Mini Zen: `GuideSprite.image` at ~26 pt plus `ZenIdleAnimation` blinks, offset 18 pt
right and 22 pt down from the tip, flipped to the left near a screen's right edge. Reduce Motion: no trail lag,
no ripple growth. System pointer hiding: `CGSSetConnectionProperty(…, "SetsCursorInBackground", true)` loaded with
`dlsym` plus `CGDisplayHideCursor`, balanced by our own flag; if the symbol is missing the pointer still shows
(over the system one) and nothing breaks. `applicationWillTerminate`, the watchdog restart and `end()` always show
the system pointer again. Background tasks (owner ≠ "") get the same pointer.

## P1 — Pointer motion and takeover (Neon builder A, worktree)

Report items C1, C2 (motion part), H1, A1, A2, S2 (sleep trims), W1 (pointer pace and haptics rows).

- `src/swift/control/cursor-glide.swift`: `CursorGlide` path planner (minimum-jerk, slight arc, ≤ 56 pt bow, kept on
  the display), salvage the maths from tag `live-session-scrapped:src/swift/live/cursor-glide.swift` using
  `PointerPace.pointsPerSecond` (durations clamped 0.12–0.45 s normal, up to 0.9 s slow, 120 Hz steps), and a runner
  that checks `keepGoing()` before every step.
- `ComputerControl`: one `movePointer(to:isDragging:)` used by click, drag, scroll, mouseMove and clickAt; glides at
  `config.pointerPace` (Reduce Motion → instant); calls the `ZenPointer` API at the points in the P0 table; for
  `.press` / `.typeInto` calls `reach(frame:kind:)` with the element's current frame (skip zero/off-screen frames).
  Trim fixed sleeps per the report (S2) without going below 0.04 s. `ZenPointer` is injected
  (`var pointer: ZenPointerShowing = ZenPointer.shared`) so tests use a fake.
- Takeover (H1): `src/swift/app/takeover-detector.swift` (salvage `live-session-scrapped:src/swift/live/takeover.swift`:
  ≥ 24 pt within 150 ms, or any press/scroll/drag of yours; Zen's own events, told apart by pid, never count).
  `HandsOnWatch` gets `setWatchingMoves(_:)`: a second, listen-only tap for mouseMoved/dragged/scrollWheel that
  exists only while armed (controller arms it from `ZenPointer.shared.onActiveChange`). On takeover:
  `ComputerControl.yield(owner:)` refuses further steps for that owner with "The user took the mouse back. Stop using
  the screen, say in a few words what's left, and wait." until their next request (`startsOver`), and the in-flight
  step stops at its next `keepGoing()`. Controller then calls `ZenPointer.shared.yield()`, `screenGlow` fades, a
  `Haptics.tap(.alignment)`, `Chime.yielded`, and the notch's working strip reads "You've got it" with its ■ still there (a card would cover the ■).
- `src/swift/audio/haptics.swift`: `Haptics.tap(_:)` behind `config.isHapticsEnabled`, injectable performer; taps on
  talk key down/up, Show Zen snap, confirm card shown, takeover, screen task done. Never per frame.
- `Chime.yielded` (soft Tink, ~0.22) and `sent` a little quieter.
- Settings → Privacy (`PrivacyPane`): "Pointer pace" Slow / Normal / Instant; Mac control help text "Read apps,
  move Zen's pointer, click and type. Move your mouse any time to take over." Settings → General: "Trackpad taps".
- Tests: `cursor-glide-tests.swift`, `takeover-tests.swift`, control tests with a fake `ZenPointerShowing`
  (order of calls, yield refuses the next step, glide stops mid-way), haptics with a fake performer.

## P2 — Step labels, narration, guardrail (Neon builder B, worktree)

Report items V1, V2, S2 (progress timing), S3.

- V1: `summarizeTool` (`src/typescript/tasks.ts`) names targets for press / type_into via `listedControl`, and
  app / pane / caption for ui_elements, read_text, read_document, point_at, open_settings_pane, mac_control,
  computer_batch; never the typed text. `codex.ts` fills `summary` with it for ChatGPT tools. `HUD.describe` gets a
  case for every `mcp__zen__*` tool ("Pressing Send", "Typing into Search", "Reading Safari", "Opening Privacy
  settings", "Double-clicking", "Dragging", "Scrolling"); nothing falls through to "Clicking" except a real click.
- V2: `Intent.spokenStep(tool:summary:)` names a safe app or pane ("Opening Safari."); the fixed lines join
  `KokoroEngine.commonLines`.
- S2: `Constants.screenProgressAfterSeconds = 2.8` for screen tools in `sayProgress`.
- S3: `QuickCommand` media words need a noun ("skip this song", "pause the music") on hands-free turns (wake word,
  follow-up); a held ⌥ keeps the bare words.
- Tests: bun tests for summaries (incl. a password field never echoing its text), Swift tests for describe,
  spokenStep and QuickCommand.

## P3 — Live notch, streamed text, confirm target (Neon builder C, worktree)

Report items N1, N2, T1, S1, H2.

- N1: while Zen acts on the screen, the notch keeps a compact working strip with the live step and a Stop (■)
  button that does what Esc does; replaces the "Zen is using your screen" notice every 8 s. Background-only work
  (no screen) folds away as today. One surface only.
- N2: the notch glow stays on (low) while Zen looks or acts; `ScreenGlow` gets looking / acting / yielded levels.
- T1: in Silent mode (or a muted Mac) each finished sentence streams into the notch reply as it arrives; `.result`
  finalises it without duplicating.
- S1: talk-key release pops the mascot at once; the live words stay up through transcribing and thinking.
- H2: while a confirm card waits, the target control (listed element or click point) has a steady amber pixel
  outline; it goes with Allow, Skip, Esc, a spoken answer or an app switch. Keycap hints "Skip · Esc", "Allow ↵".
- Tests: island state, HUD transitions, reply streaming (order, stale seq, Esc, no duplicate), confirm ring.

## Ownership and merge order

Shared files (controller.swift, hud.swift, computer-control.swift) are edited by more than one package: keep each
change in its own function or extension where possible, and don't reformat or move code you don't change.
Merge order: P2 (smallest), P1, P3, then P0 integration and fixes. Claude merges, runs `./test.sh`, builds the dev
app and runs the live checks below.

## Builders' rules

- Work only in your worktree; commit there (small commits, message ends with the co-author line); never push, never
  switch the main checkout's branch, never touch `/Applications/PixelZen.app` or launch any PixelZen.
- Setup: `ln -s /Users/harshapalegar/pixelzen/node_modules node_modules` and
  `ln -s /Users/harshapalegar/pixelzen/.deps .deps` in the worktree if missing.
- Check: `./node_modules/.bin/tsc --noEmit -p .`, `bun test ./src/typescript`, `swift format lint --strict -r
  src/swift tests/swift`, `swift build`, and `swift test` filtered to your tests with the CLT flags from `test.sh`.
- Disk: check `df -h /` before each Swift build or test; stop and report if free space is under 2.5 GB. Delete your
  worktree's `.build` when you're done.

## Live checks on this Mac (Claude, after merge)

Dev build `ZEN_VERSION=1.4.9 ZEN_BUILD=160 ./build.sh` (above 1.4.2 (154) so the updater leaves it alone); only
after the installed app is idle and the owner's work isn't interrupted. No microphone: requests by `say` text.

1. Zen's pointer: `control` hook clicks in a TextEdit window at Slow / Normal / Instant: system pointer hidden only
   while acting, Zen's pointer and mini Zen follow the glide, ripple on click, back to the real pointer after 2.5 s,
   system pointer visible again; screenshots taken mid-glide don't contain the overlay.
2. AX press / type_into: Zen's pointer reaches the button, outline flashes, real pointer unmoved.
3. Takeover: a synthetic user mouse move (pid 0) during a slow glide stops it, pointer shown at once, one notice,
   next step refused until a new request; Zen's own moves never trigger it.
4. Stop: Esc and the notch Stop mid-glide end everything; quit mid-glide leaves the system pointer visible.
5. Labels: a scripted turn shows "Pressing …", "Typing into …" in the notch for Claude and ChatGPT.
6. Silent mode streaming, confirm ring, media guardrail via `say`, haptics via the hooks.
7. `Scripts/idle-test.sh` after all of it; `Scripts/click-test.sh`; `windows` hook shows no leftover panel.
