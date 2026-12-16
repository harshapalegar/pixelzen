# 1.2 Show me: the build plan

Started 6 December 2026, on branch `zen/1.2-show-me` (from `zen/m0-foundation` at 64ce439, release 1.1.1). This turns
[PRODUCT-ROADMAP.md](PRODUCT-ROADMAP.md) §7 ("Ask where something is, and Zen shows you") into work packages. Each
package says what exists today (with the code), what changes, who builds it, how it's tested, and when it's done. A
package lands only when its tests pass and nothing in [TESTING.md](TESTING.md) got worse.

Demo, when it's finished: "Where do I turn on FileVault?" Zen opens System Settings at Privacy & Security, flies out of
the notch, puts a ring around the FileVault switch, says "It's the FileVault switch, right here", and keeps the ring on
it as you scroll. You click it; Zen sees the click and flies home.

## The rules

Everything in [FOUNDATION-PLAN.md](FOUNDATION-PLAN.md) "The rules" still holds: data stays in `~/.pixelzen`, voice on
the Mac, no meters, Zen never watches, risky actions ask first, untrusted text can't steer Zen, idle CPU at or below
0.5%, decisions in small pure types with unit tests, saved files only grow, one log line per new behaviour, a harness
for every live check, `./test.sh` before every merge.

Rules this phase adds:

1. **Overlays never get in the way** (roadmap §4). Every ring, caption, arrow and flight window is click-through
   (`ignoresMouseEvents`), `sharingType = .none` (kept out of Zen's own screenshots, ⇧⌘4/⇧⌘5 captures and shared
   windows), non-activating, `canJoinAllSpaces` + `fullScreenAuxiliary`, and built on
   [overlay-panel.swift](../../src/swift/notch/overlay-panel.swift) for full-screen Spaces.
2. **Nothing runs while nothing is shown.** No timers, display links or AX observers exist without a ring on screen.
   Under 3% CPU while one ring follows a control.
3. **A ring is never stale.** When Zen can't confirm where the control is, the ring goes away. Wrong is worse than
   gone.
4. **Read-only means look only.** With the trust level at Read-only ("just show me"), pointing and walkthroughs work
   and nothing is ever clicked, typed or pressed, including by a walkthrough.
5. **Ask, don't guess.** An ambiguous target ("the toggle" with three toggles) gets a question, never a ring on the
   wrong one.
6. **`controller.swift`, `computer-control.swift`, `codex.ts` and `session.ts` are integration files.** Only the
   integrator (Claude) edits them, so parallel agents never collide in them. Builders add new files and expose small
   entry points; the integrator wires them in.

## Who builds what

The work is split by what each model does best, and every package is reviewed by Claude before it merges.

| Builder | Strengths used | Packages |
| --- | --- | --- |
| **ChatGPT** (Codex, GPT-6.2 Sol, high effort) | Precise systems code, state machines, Accessibility APIs, TypeScript tool plumbing, exhaustive unit tests | 1 (intent), 2a (`point_at` and target resolution), 4 (following the control), 5 (menus, Settings panes), 6a (walkthrough engine), 9a (the ⌥⌘ chord, pointer sampling, "this") |
| **Gemini** (Gemini 4 Neon, high) | Visual and motion work, SwiftUI/AppKit drawing, image matching, long documents | 2b (ring, caption, arrow), 3 (the flight), 4b (window-patch tracking), 6b (walkthrough card), 9b (the flames), 10 (whole documents), 11 (first run) |
| **Claude** (integrator and reviewer) | Review, security-sensitive code, integration, harnesses, live checks | 7 (screen privacy), 8 (harnesses and fixtures), all wiring into the integration files, review of every package, release |

**How a package moves:** builder writes code and unit tests in its own new files → runs its tests → reports the files
and test output → Claude reviews the diff (correctness, the rules above, leaks, CPU, edge cases) → fixes go back to the
builder or Claude makes small ones → Claude wires it in, runs `./test.sh` and the package's harness → commit and push.

**Disk.** The Mac has about 4 GB free. Builders share one checkout (no worktrees, which would each need their own
~1 GB `.build`). They never run `./build.sh`, `release.sh` or `swift test` without a filter, and delete
`swiftpm-testing-helper` e5rt caches after a test run. If a build fails in a file they don't own, they wait and retry
rather than edit it.

## Order

| # | Package | Roadmap item | Builder | Wave | Ships in |
| --- | --- | --- | --- | --- | --- |
| 1 | Show me, or do it | 1 | ChatGPT | A | 1.2 core |
| 2a | `point_at`: one tool, both engines, exact targets | 2 | ChatGPT | A | 1.2 core |
| 2b | The ring, the caption, the arrow | 2 | Gemini | A | 1.2 core |
| 3 | Zen flies to it and back | 2 | Gemini | B | 1.2 core |
| 4 | It follows the control | 3 | ChatGPT (4a), Gemini (4b) | B | 1.2 core (4a), 1.2.x (4b) |
| 5 | Menus and System Settings | 2 | ChatGPT | B | 1.2 core |
| 6 | Walkthroughs | 4 | ChatGPT (6a), Gemini (6b) | C | 1.2 core |
| 7 | Screen privacy | 8 | Claude | A | 1.2 core |
| 8 | Harnesses, the 50-target fixture, the matrices | Done when | Claude | A–C | 1.2 core |
| 9 | Show Zen: hold ⌥⌘ and point, with flames | 5 | ChatGPT (9a), Gemini (9b), Claude (9c) | C | 1.2 core |
| 10 | The whole document | 6 | Gemini | D | 1.2.x |
| 11 | A first run that does things | 7 | Gemini | D | 1.2.x |

Waves run in parallel inside themselves; a wave starts when the packages it needs have merged. Wave A needs nothing.
Wave B needs 2a and 2b. Wave C needs 4a and 5 (and 2b's ring shapes for 9b). Wave D needs the core.

---

## 1. Show me, or do it

**Today.** Every screen request is a "do it" request. The engines get the context pack
([context-pack.swift](../../src/swift/control/context-pack.swift)) and the control tools
([control.ts](../../src/typescript/control.ts)) and act. Read-only ([trust.ts](../../src/typescript/trust.ts)) refuses
every action with "Zen is set to read-only", so on a Read-only Mac "how do I turn on FileVault?" gets words only.

**Change.**

- A pure classifier, `GuideIntent.classify(text) -> .show | .act | .unclear` (Swift,
  `src/swift/guide/guide-intent.swift`), mirrored in TypeScript (`src/typescript/guide-intent.ts`) for the system
  prompt hint. "Where is…", "where do I…", "how do I…", "show me…", "which button…", "find the…" → show. "Turn on…",
  "turn off…", "change…", "set…", "open… and…", "click…", "do it" → act. Both or neither → unclear.
- The intent goes to the engine as one note before the request: `Intent: show (point, don't act)` or `Intent: act`.
  An unclear request gets no note (otherwise "what time is it" would be met with "do it, or show you?"); the system
  prompt tells the engine to ask "Want me to do it, or show you?" when a *screen* request is unclear.
- With Read-only on, the intent is always show, and `point_at` (package 2a), `ui_elements`, `read_text` and
  `screenshot` stay allowed. The refusal text changes to "Zen is set to just show you (Settings → Privacy): point with
  point_at instead."
- Settings → Privacy renames Read-only to **"Just show me"** with the subtitle "Zen points and explains, and never
  clicks or types." The stored value stays `readOnly` (saved files only grow).
- An answer to "Want me to do it, or show you?" ("show me", "do it", "you do it", "just show me") is understood by the
  same classifier on the next turn.

**Tests.**

Unit (`tests/swift/guide-intent-tests.swift`, `src/typescript/guide-intent.test.ts`, the same table in both):

| # | Said | Expected |
| --- | --- | --- |
| 1.1 | "Where do I turn on FileVault?" | show |
| 1.2 | "How do I change my wallpaper" | show |
| 1.3 | "Show me the export button" | show |
| 1.4 | "Which one is the Wi-Fi setting" | show |
| 1.5 | "Turn on FileVault" | act |
| 1.6 | "Change my wallpaper to blue" | act |
| 1.7 | "Click export" | act |
| 1.8 | "FileVault" | unclear |
| 1.9 | "How do I turn on FileVault, actually just do it" | act (the later clause wins) |
| 1.10 | "Can you turn on dark mode" | act |
| 1.11 | "Where's my Downloads folder" | show |
| 1.12 | "show me how to do it" / "you do it" as replies | show / act |
| 1.13 | Empty string, emoji only, 2,000 characters | unclear, no crash, under 1 ms |
| 1.14 | Uppercase, trailing punctuation, "um, where is…" fillers | same as the clean form |

Trust (`src/typescript/trust.test.ts`, extended):

- 1.15 Read-only: `point_at`, `ui_elements`, `read_text`, `screenshot`, `zoom` allowed; `press`, `type_into`,
  `left_click`, `key`, `type`, `computer_batch`, `mac_control`, Bash and file edits denied with the new text.
- 1.16 Ask for risky and Full: `point_at` never asks (it changes nothing).
- 1.17 A saved config with `readOnly` loads as "Just show me"; a config written by 1.1.1 loads unchanged.

Live: `Scripts/intent-test.sh` sends 1.1, 1.5 and 1.8 through the dev hook with each engine and checks the
`guide: intent show|act|unclear` log line and that 1.8 gets the question.

**Done when** the table passes in both languages, the trust tests pass, and on Read-only "where's the FileVault switch"
produces a ring and no action, on both engines.

---

## 2a. `point_at`: one tool, both engines, exact targets

**Today.** The engines can list controls (`ui_elements`, numbered, each number tied to its `AXUIElement`;
[ui-elements.swift](../../src/swift/control/ui-elements.swift)) and see numbered marks on screenshots
([screen-marks.swift](../../src/swift/control/screen-marks.swift)), but nothing is ever shown to the person.

**Change.**

- A new tool in [control.ts](../../src/typescript/control.ts), so both engines get it (Codex reads the same list through
  `dynamicToolsFor`):

  ```
  point_at({ element?: number, coordinate?: [x, y], caption: string, say?: string, step?: { index, total } })
  ```

  `element` is a number from the latest `ui_elements` list or marked screenshot; `coordinate` is a point in the latest
  screenshot, only where there is no accessibility. Exactly one of the two. `caption` is at most 60 characters.
- It's a looking tool: not in `SCREEN_ACTIONS`, never waits for the screen lease, never needs approval, allowed on
  Read-only.
- Swift resolves the target (`PointTarget`, `src/swift/guide/point-target.swift`, pure where possible):
  - From an element: its live `AXUIElement` and current frame. Gone → error "That control is gone; list again".
    Number from an old list → the same "a number stands for the control it was listed with" rule `press` uses.
  - From a coordinate: screenshot pixels → global points through the stored capture rect, then the element under that
    point (`AXUIElementCopyElementAtPosition`) if there is one, so even a coordinate target becomes a tracked control.
  - Out of view (the element's frame is outside its window's visible area): `.offscreen(edge:)`, so the ring layer
    shows an edge arrow and Zen says "scroll down a little".
  - Tiny (under 24×24 points): ring grows to a 24×24 minimum around the centre.
  - On another display: the display it's on is part of the result.
- The tool answers the engine in one line: `Pointing at "FileVault" (switch) in System Settings.` or the error.
- Log: `guide: point element 12 "FileVault" switch in System Settings (display 1)`.
- One ring at a time in 1.2 (a walkthrough moves it). A new `point_at` replaces the old ring.
- Dismissal is owned by the ring layer (2b) but decided here: `PointSession` ends on (1) the person clicks inside the
  target's frame, (2) Esc, (3) "thanks", "got it", "ok" heard as the next utterance, (4) the control is gone,
  (5) 60 s without movement, (6) a new request. Each ending logs `guide: ring ended (reason)`.

**Tests.**

Unit (`tests/swift/point-target-tests.swift`, `src/typescript/point.test.ts`):

- 2a.1 Element number from the latest list → resolves to its frame.
- 2a.2 Element number from an older list of the same window → resolves (same rule as `press`).
- 2a.3 Unknown number → the "list again" error; no ring.
- 2a.4 Both `element` and `coordinate`, or neither → schema error that names the problem.
- 2a.5 Coordinate in a 2× screenshot of the second display → correct global points (table of 4 display layouts:
  side by side, stacked, negative origin left, mixed scale).
- 2a.6 Frame below the window's visible area → `.offscreen(.bottom)`; above → `.offscreen(.top)`.
- 2a.7 4×4 frame → 24×24 ring centred on it.
- 2a.8 Caption over 60 characters → cut at a word with an ellipsis.
- 2a.9 `point_at` on Read-only → allowed; never in `SCREEN_ACTIONS`; never asks on Ask for risky.
- 2a.10 Codex: the tool appears in the dynamic tool list and `TOOLS_FINGERPRINT` changes (old threads get a fresh
  thread, as today).
- 2a.11 `PointSession` endings: each of the six reasons, given a scripted sequence of events, ends with that reason
  and only once.
- 2a.12 A click outside the target doesn't end it; a click inside does; a click inside after the control moved uses
  the new frame.

Live (`Scripts/point-test.sh`, dev hook `point`): open System Settings → General, list controls, point at "About",
check the ring window's frame against the element's frame (within 2 points), click it with a synthetic event, check
`guide: ring ended (clicked)`.

**Done when** the unit tests pass, `point-test.sh` prints OK on both engines, and the 50-target fixture (package 8)
gets at least 45 right on the first try on each engine.

---

## 2b. The ring, the caption, the arrow

**Today.** The only overlay is the screen glow ([screen-glow.swift](../../src/swift/notch/screen-glow.swift)), a
full-display click-through panel with `sharingType = .none`.

**Change** (new files under `src/swift/guide/`, Paper boards first when Paper is reachable):

- `RingPanel`: one borderless, non-activating `NSPanel` per ring, just big enough for the ring, caption and arrow
  (never full-screen), `ignoresMouseEvents = true`, `sharingType = .none`, level just above the target's window
  (`.floating`, `.popUpMenu` for menus), `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary,
  .stationary, .ignoresCycle]`, kept on the active Space with `OverlayPanel.keepOnActiveSpace`.
- The ring: a rounded rectangle 6 points outside the control's frame, corner radius following the control's (a switch
  is a pill), 3 points of Zen's accent with a 1-point dark outline outside and a 1-point light outline inside, so it
  reads on white, black and photos. A soft pulse twice on arrival, then still (no animation while still: CPU).
- The caption: a pill beside the ring in the pixel font
  ([pixel-font.swift](../../src/swift/notch/pixel-font.swift)), on the side with the most room (right, left, below,
  above, in that order), never covering the control, kept on the same display.
- The edge arrow for `.offscreen`: a pixel arrow at the window's edge pointing where the control is, with "Scroll down
  a little" as its caption.
- Reduce Motion (`NSWorkspace.accessibilityDisplayShouldReduceMotion`): no pulse, a 150 ms fade instead.
- VoiceOver: the caption is posted as an announcement (`NSAccessibility.post(… .announcementRequested)`).
- Hidden while ⇧⌘3/⇧⌘4/⇧⌘5 is in use: `sharingType = .none` keeps them out of the capture; additionally, when
  `screencaptureui` becomes active the panels fade out and come back when it quits.
- A dev hook `ring x y w h caption` shows a ring at a frame, so it can be built and screenshotted with no engine.

**Tests.**

Unit (`tests/swift/ring-layout-tests.swift`, all pure geometry in `RingLayout`):

- 2b.1 Ring rect = control frame inset by −6 on each side.
- 2b.2 Caption goes right when there's room; left at the right screen edge; below at the top-right corner; above at
  the bottom-right corner.
- 2b.3 Caption never intersects the control's frame (property test over 1,000 random frames and screens).
- 2b.4 Caption and ring stay inside the target's display (multi-display table, including a negative-origin display).
- 2b.5 Panel frame = union of ring, caption and arrow, plus 4 points; never larger than 600×400 for a normal control.
- 2b.6 Corner radius: pill for a switch (height/2), 6 for a button, 2 for a row.
- 2b.7 Edge arrow placement for each of the four edges.

Live (`Scripts/ring-test.sh`):

- 2b.8 The panel isn't in `CGWindowListCreateImage` of the whole screen with `.excludeDesktopElements` off, nor in a
  `screencapture -l<window>` of the window under it, nor in Zen's own `screenshot` tool output (pixel check at the
  ring's position against a capture without the ring).
- 2b.9 A synthetic click at the ring's centre reaches the control underneath (the control's value changes).
- 2b.10 Light mode, dark mode, a white page, a black page, a photo desktop: screenshot each (from the ring-test hook
  that renders the ring into an image) for review on a board.
- 2b.11 Full-screen Safari on its own Space: the ring shows on that Space.
- 2b.12 With Reduce Motion on, no pulse (`guide: ring shown (reduced motion)`).
- 2b.13 CPU of PixelZen with one still ring: under 1% over 30 s (`ps` sampling in the harness).

**Done when** the layout tests pass, `ring-test.sh` passes 2b.8–2b.13, and the boards look right in both themes.

---

## 3. Zen flies to it and back

**Today.** The desktop pet ([desktop-pet.swift](../../src/swift/pet/desktop-pet.swift),
[pet-physics.swift](../../src/swift/pet/pet-physics.swift)) walks, falls and goes back to the notch
(`goBackToNotch`), with its own panel and display link.

**Change.**

- `FlightPath` (pure, `src/swift/guide/flight-path.swift`): from the notch (or the pet's current spot) to a perch
  beside the ring, on the side opposite the caption, never overlapping the ring or the control, as a gentle arc
  (quadratic Bézier, peak 60 points above the straight line), 450–900 ms by distance, ease-in-out. Across displays:
  if the target display has a notch, Zen comes out of that notch instead of crossing the gap.
- `GuideFlight` drives Zen's sprite in its own click-through panel (`sharingType = .none`) with a display link that
  exists only while flying, then rests with a pixel arrow pointing at the ring. Settled: no display link.
- Zen says the step while flying (the reply audio starts with the flight, not after it).
- Home: when the ring ends (any reason in 2a), Zen flies back to where it came from, then the panel closes.
- If the desktop pet is out, the pet itself flies (reusing its panel), and flies back to where it was.
- Reduce Motion: no flight; the ring and caption only (as the roadmap says).
- A new ring while Zen is mid-flight retargets from where Zen is, without a jump.

**Tests.**

Unit (`tests/swift/flight-path-tests.swift`):

- 3.1 Perch never intersects the ring rect or the control (property test, 1,000 random targets).
- 3.2 Perch is on the side opposite the caption; when that side has no room, the next free side.
- 3.3 Duration 450 ms for under 200 points, 900 ms for over 1,500, linear between.
- 3.4 Path's points stay inside the union of the displays (no flying through the gap between two displays).
- 3.5 Target on display 2 with a notch → start point is display 2's notch.
- 3.6 Retarget mid-flight → new path starts at the current position, and the velocity is continuous.
- 3.7 Reduce Motion → no path; perch only.

Live (`Scripts/flight-test.sh`): fly to four corners and back, then check the display link is gone
(`guide: flight idle`), CPU back under 0.5% within 2 s, and that no flight frame appears in a capture.

**Done when** the tests pass and the flight looks right on a recorded run (`preview` of the flight at 60 fps).

---

## 4. It follows the control

### 4a. With accessibility

**Change.**

- `RingTracker` (`src/swift/guide/ring-tracker.swift`): while a ring is up, an `AXObserver` on the target's app for
  `kAXMovedNotification`, `kAXResizedNotification`, `kAXUIElementDestroyedNotification`,
  `kAXFocusedWindowChangedNotification`, `kAXWindowMiniaturizedNotification`, plus a cheap frame read about 15 times
  a second (a timer that exists only while the ring does). Scrolling doesn't send AX move notifications in most apps,
  which is why the frame read is there.
- Pure decision (`TrackDecision.next(previous, reading) -> .stay | .move(rect) | .hide(reason) | .end(reason)`):
  - Same frame → stay.
  - New frame, still in the window's visible area → move (animated 80 ms, or instantly with Reduce Motion).
  - Out of the visible area → the edge arrow (2b) until it comes back.
  - Covered by another window (the topmost window at the control's centre isn't the target's) → hide, and show again
    when it's uncovered.
  - The window went to another Space or was minimised → hide.
  - Destroyed, or three reads in a row fail → end ("It's gone. Ask me again.").
  - The display arrangement changed → re-read at once.
- Log lines: `guide: ring moved`, `guide: ring hidden (covered|offscreen|space)`, `guide: ring ended (gone)`.

**Tests.**

Unit (`tests/swift/ring-tracker-tests.swift`, a table of readings → decisions):

- 4a.1 Unchanged frame for 100 readings → only `.stay`.
- 4a.2 Frame shifts 40 points up (scroll) → `.move`.
- 4a.3 Frame leaves the window's visible area → offscreen at the right edge; back in → `.move`.
- 4a.4 Topmost window at the centre is another app's → `.hide(covered)`; then the target's again → shown.
- 4a.5 Window minimised → hide; unminimised → shown.
- 4a.6 One failed read → stay; three in a row → `.end(gone)`.
- 4a.7 Destroyed notification → `.end(gone)` at once.
- 4a.8 Display change → immediate re-read requested.
- 4a.9 Tracker teardown removes the observer and the timer (no references left: checked with a weak reference).

Live (`Scripts/follow-test.sh`, using the dictation test app as a scripted target plus System Settings):

- 4a.10 Scroll the target's list by 3 pages and back: ring follows; the ring's frame stays within 2 points of the
  control's after each scroll settles.
- 4a.11 Resize the window: follows.
- 4a.12 Move the window to the other display: follows.
- 4a.13 Cmd-Tab to another app whose window covers it: hidden within 100 ms; back: shown.
- 4a.14 Switch Spaces: hidden on the other Space, back on return.
- 4a.15 Close the window: ended, "It's gone."
- 4a.16 CPU while following, 60 s with scrolling: under 3%; after the ring ends: under 0.5% within 2 s.

**Done when** 0 stale rings across the matrix (scroll, resize, move, Space, display, cover, close) on two Macs, and the
CPU limits hold.

### 4b. Without accessibility (1.2.x)

Figma's canvas, video, games and images. `PatchTracker`: when the target came from a coordinate with no element
under it, capture a 96×96 patch around it, then while the ring is up capture that one window at 4 fps
(ScreenCaptureKit, `SCContentFilter` for the window only) and find the patch with normalised cross-correlation in a
search area around the last spot. Below 0.7 match for 3 frames → the ring fades: "It moved. Ask me again."
Unit tests on recorded frame sequences (pan, zoom, occlusion); CPU under 3%; the capture stops when the ring ends;
the ledger notes the window capture.

---

## 5. Menus and System Settings

**Change.**

- **Menus:** when the target is a menu-bar item (from `ui_elements` with `scope: "menu"`), `point_at` opens its menu
  path (pressing the top-level menu and each submenu with `AXPress`, which shows them without choosing), rings the
  item inside the open menu (a ring panel at `.popUpMenu + 1`), and the reply includes its keyboard shortcut read from
  `kAXMenuItemCmdChar` / `kAXMenuItemCmdModifiers` as "⇧⌘E". If the person closes the menu, the ring ends.
- **System Settings:** a `SettingsPane` table (`src/swift/guide/settings-panes.swift`) of the common panes and their
  `x-apple.systempreferences:` URLs (Wi-Fi, Bluetooth, Network, Notifications, Sound, Focus, Screen Time, General,
  Appearance, Accessibility, Control Centre, Siri, Privacy & Security, Desktop & Dock, Displays, Wallpaper, Battery,
  Lock Screen, Touch ID & Password, Users & Groups, Passwords, Internet Accounts, Keyboard, Trackpad, Mouse, Printers,
  FileVault (Privacy & Security anchor), Login Items). A tool `open_settings_pane({ pane })` (looking, allowed on
  Read-only, since opening a pane changes nothing) opens it, waits for the window, and answers with the pane's
  controls list, so the engine can `point_at` straight after.
- The system prompt line for guiding: "For System Settings, open_settings_pane first, then point_at. For a menu
  command, list with scope menu and point at the item."

**Tests.**

- 5.1 Every pane in the table opens to the right title on macOS 26 (live, `Scripts/settings-panes-test.sh`, which
  logs any pane whose URL no longer works; the table has a fallback of opening System Settings and searching).
- 5.2 Shortcut formatting: ⌘, ⇧⌘, ⌥⌘, ⌃⌥⇧⌘, function keys, no shortcut (unit).
- 5.3 Menu path open/close: Keynote → File → Export To → PDF… rings "PDF…" and says no shortcut; Finder → File →
  New Folder rings it and says "⇧⌘N" (live).
- 5.4 Closing the menu with Esc ends the ring with `guide: ring ended (menu closed)`.
- 5.5 `open_settings_pane` on Read-only is allowed and logs `guide: settings pane …`.

**Done when** 5.1 passes for every pane (or each failure has a working fallback) and 5.3 passes in Finder, Keynote,
Safari and Mail.

---

## 6. Walkthroughs

### 6a. The engine

**Change.**

- `Walkthrough` (pure, `src/swift/guide/walkthrough.swift`): a goal, up to 20 steps, each with a target description,
  a caption, the evidence it's done, and a status (pending, current, done, skipped, failed). Moves: `next`, `back`,
  `skip`, `stop`, `detour`, `resume`. A failed step is never retried silently: the walkthrough asks ("That didn't
  work. Try again, or skip it?").
- Step evidence, checked by the tracker without a screenshot: the ringed control was clicked (the click landed inside
  its frame and its value changed or a new window/sheet/page appeared), a field's value changed to non-empty, a new
  window title or browser address appeared, or the person said "next" / "done". A click on a control with nothing to
  read (a wallpaper's thumbnail) is taken as done after 1.5 s, 5 s in a browser.
- The brain side (`src/typescript/walkthrough.ts`): a `guide_steps` tool the engine calls once with the plan
  (`[{ caption, say }]`), then `point_at` with `step: { index, total }` for each step as it gets there. The engine is
  told to re-read the screen at each step and adapt if the app looks different. After something the person says it may
  point at any step (the plan follows), or start another plan in place of this one; each request says where the
  walkthrough is.
- Detours: if the front app changes away from the walkthrough's app for more than 10 s, the walkthrough pauses
  (`guide: walkthrough paused at step 3`); the island keeps "Paused at step 3 of 6 · Continue". "Continue" or coming
  back to the app resumes at the same step. After a minute paused, or while a task is at work, the resting notch is free
  and the open one keeps the card; after an hour without a step the walkthrough ends (MULTITASK-PLAN.md, B4).
- Slow pages: after a step, wait until the browser's `AXLoaded`/busy indicator clears or 5 s, then re-read.
- Saved with the thread (as task records are) so a relaunch within the hour can show "Paused at step 3 of 6".
- On Read-only, a walkthrough never presses anything, ever: the person does every step.

**Tests.**

Unit (`tests/swift/walkthrough-tests.swift`):

- 6a.1 Plan of 6 → current step 1; `next` ×5 → step 6; `next` → finished.
- 6a.2 `back` from step 1 → stays at 1; from 3 → 2, and step 3 returns to pending.
- 6a.3 `skip` marks skipped and moves on; the summary says "5 done, 1 skipped".
- 6a.4 A plan of 21 steps → cut to 20 with a note to the engine.
- 6a.5 Evidence: click inside the frame + value change → done; click outside → not done; "next" → done.
- 6a.6 A failed step → status failed and the ask, never an automatic retry.
- 6a.7 Detour for 9 s → still running; 11 s → paused; back → resumed at the same step.
- 6a.8 Saved and loaded (JSON round trip, and loading a record with unknown fields from a newer version).
- 6a.9 Read-only: no move ever produces an action.

Brain (`src/typescript/walkthrough.test.ts`): 6a.10 `guide_steps` validates 1–20 steps; 6a.11 `point_at` with a step
beyond the plan is an error; 6a.12 a scripted engine run (`Scripts/scripted-codex.ts`, `scripted-claude.ts`) of the
FileVault walkthrough drives three steps with fake evidence.

Live (`Scripts/walkthrough-test.sh`): the ten scripted walkthroughs (package 8), run with a human tester and with the
scripted engine.

### 6b. The card

The island shows "Step 3 of 6: Click Security" with a thin pixel progress bar, and Back / Next / Stop on hover (touch
on the camera island). Finished: "All 6 steps done" for 3 s. Paused: "Paused at step 3 of 6 · Continue". VoiceOver
reads each step. Built as a new island state in [island-state.swift](../../src/swift/island/island-state.swift) by the
integrator, from Gemini's views in `src/swift/guide/walkthrough-card.swift`.

Tests: island-state unit tests for every transition (6b.1–6b.6: start, next, back, pause, resume, finish) and
snapshots of the card in both themes.

**Done when** first-time testers finish at least 8 of the 10 walkthroughs, including one with a detour in the middle.

---

## 7. Screen privacy

**Today.** The context pack never reads a password field's text, but screenshots (`screenshot`, `zoom`,
`computer_batch`) send the screen as it is, password fields and password managers included.

**Change.**

- `Redactor` (`src/swift/control/redaction.swift`): before any screenshot leaves the Swift app, every secure text
  field's frame in the captured area (`AXSecureTextField` / subrole `AXSecureTextField`, found by a quick walk of the
  front window and any visible dialog) is filled solid black, and every window belonging to a password manager
  (1Password, Bitwarden, Dashlane, Keeper, LastPass, Enpass, Proton Pass, Apple Passwords, Keychain Access) is
  blacked out entirely, using `CGWindowListCopyWindowInfo` bounds.
- **Never look at:** a list of apps in Settings → Privacy (password managers on by default, plus anything the person
  adds, such as a bank or a health app). Their windows are blacked out in screenshots, `ui_elements` and `read_text`
  refuse them ("PixelZen is set never to look at 1Password"), and the context pack gives only the app name.
- **What this thread sent:** every screenshot, zoom, document and file Zen sent from a thread is listed in the thread
  (time, kind, app, redactions applied), the start of the 1.6 ledger. Stored in the thread's archive record.
- If the redaction walk times out (300 ms), the screenshot is refused rather than sent unredacted, with
  "Zen couldn't check this screen for passwords, so it didn't look."
- Log: `privacy: screenshot redacted 2 fields, 1 window (1Password)`.

**Tests.**

Unit (`tests/swift/redaction-tests.swift`):

- 7.1 Secure field frames → black rects at the right pixels in a 2× capture of a second display.
- 7.2 A secure field half outside the capture → only the visible part filled.
- 7.3 Password manager window behind another window → only its visible region filled (it's under the other window).
- 7.4 Never-look-at app in front → whole window black; context pack has app name only.
- 7.5 Redaction walk timeout → refusal, never an unredacted image.
- 7.6 Default list contains the nine password managers; user additions persist and old configs load.

Live (`Scripts/privacy-test.sh`): the dictation test app with a password field containing a known string and a
coloured background; take a Zen screenshot; check the field's pixels are black and the rest unchanged; then the same
with 1Password (or Keychain Access) open. `read_text` and `ui_elements` against a never-look-at app return the refusal.

**Done when** 7.1–7.6 pass and the live test shows no password pixels in any screenshot path (`screenshot`, `zoom`,
`computer_batch`, marks on and off).

---

## 8. Harnesses, the fixture, the matrices

- **The 50-target fixture** (`tests/fixtures/show-me-targets.json`): 50 questions with the app state to set up and the
  expected control (role + label): System Settings ×10 (FileVault, Wi-Fi, Bluetooth, Night Shift, Do Not Disturb,
  key repeat, trackpad tap to click, AirDrop, login items, wallpaper), Finder ×5, Mail ×5, Safari ×5, Chrome ×5,
  Keynote ×5, Xcode ×4, Slack ×4, Preview ×4, and three deliberately ambiguous ones ("the toggle") that must get a
  question. Three Figma coordinate targets wait in the file's `later` list for package 4b.
- `Scripts/show-me-test.sh`: runs the fixture against an engine through the dev hook, sets up each app state, asks,
  waits for `guide: point …` or the question, compares, and prints a score per engine and every miss.
- `Scripts/capture-test.sh`: rings and flights never appear in Zen's screenshots, `screencapture -l`, `screencapture`
  of the whole screen, Mission Control (screenshot during it), or a shared window (checked with ScreenCaptureKit's
  window filter, which is what Zoom and Meet use).
- `Scripts/follow-test.sh`, `ring-test.sh`, `flight-test.sh`, `point-test.sh`, `walkthrough-test.sh`,
  `privacy-test.sh`, `intent-test.sh`, `settings-panes-test.sh` as above, all printing OK or what went wrong, all with
  `idle-test.sh` run after them.
- TESTING.md gets a "Show me" section listing these.

---

## 9. Show Zen: hold ⌥⌘ and point (1.2 core)

**The idea.** Hold **⌥⌘** and a ring of small pixel flames lights up around your pointer. Move the pointer and the ring
follows it. Over a control (a button, a field, a row, a link) the flames snap tight around that control. Over something
with no control (a photo, a chart, a Figma canvas, a video) they stay a circle around the pointer. While you hold the
keys you talk, exactly as with ⌥: "what does this do?", "make this bigger", "compare this… with this". Let go and the
flames close in, the ring flashes once, and a spark flies from it up to the notch: Zen has it. What you showed goes with
your words as text ("This = the "Export…" button in Keynote"), and as a small picture only when there's no control.

It replaces the earlier idea for this package (hold ⌥ and say "this"; ⌥-drag to circle). Plain ⌥ stays talk only, so
nothing about the pointer is ever sent unless you hold ⌥⌘. ⌥-drag already copies files in Finder, and a hidden pointer
rule surprises people; a key that lights up is honest about what Zen sees.

**Today.** The talk key is read by `DictationKeyRouter` ([dictation-gesture.swift](../../src/swift/dictation/dictation-gesture.swift)),
which already turns ⌥ + ⇧ (in either order, within 0.3 s) into dictation. The context pack
([context-pack.swift](../../src/swift/control/context-pack.swift)) reads the focused field and the selection, never the
pointer. Nothing is drawn at the pointer.

### 9a. The chord, the sampling, "this" (ChatGPT)

**The chord.**

- `DictationIntent` gets a third case, `.show`. The show chord is **the talk key + ⌘** (⌥⌘ by default). If the talk
  key is right ⌘, the chord is right ⌘ + ⌥. Settings → Keyboard shows it as key caps beside "Talk" and "Dictate", with
  an on/off switch ("Show Zen with ⌥⌘", on by default).
- Either order works, like ⇧: ⌘ then ⌥ within 0.3 s, or ⌥ then ⌘ within 0.3 s (`.upgradeToShow`, the same way
  `.upgradeToDictate` works today). ⌘ added later to a ⌥ talk hold that's already listening also upgrades it: "hold ⌥,
  start talking, press ⌘ to show".
- The flames appear only after 0.3 s with no other key, so ⌥⌘ shortcuts never flash them: ⌥⌘Esc (Force Quit), ⌥⌘D (Dock),
  ⌥⌘H (hide others), ⌥⌘V (move in Finder), ⌥⌘I, ⌥⌘T, ⌥⌘S, ⌥⌘←/→ (tabs in many apps). Listening starts at the press, as
  today (pre-roll), and is thrown away quietly if it turns out to be a shortcut.
- **Any other key while showing cancels it.** People hold ⌥⌘ and look for a letter; when the letter comes, the flames
  puff out, nothing is sent, and the key goes through to the app as normal (Zen only listens to keys, it never eats
  them). A click while showing is passed through too and doesn't cancel (⌥⌘-click opens a link in a new window, and
  that's fine).
- ⇧ added to ⌥⌘ is not dictation: the show hold carries on (⇧ is ignored).
- Double-tap ⌥⌘ locks it hands-free like the other gestures: the ring stays at the pointer and follows it until you
  press ⌥⌘ again or Esc.
- Esc cancels (puff, nothing sent). ⌘J and the menu's Talk don't show.

**What Zen samples while you show.**

- `PointerTrail` (pure, `src/swift/guide/pointer-trail.swift`): every 50 ms while the chord is held (a timer that exists
  only then), the pointer position, the time, and the element under it (`AXUIElementCopyElementAtPosition` on the
  system-wide element, 50 ms messaging timeout), climbed to the nearest listed kind (`UIElements.kinds`: a static text
  inside a button becomes the button). At most 600 samples (30 s); older ones are dropped.
- The ring snaps to an element only when the pointer has rested on it for 120 ms, so sweeping across a toolbar doesn't
  flicker from button to button.
- A secure text field, or anything in a never-look-at app (§7), is never sampled: the ring goes grey and the caption
  says "Zen doesn't look at passwords" / "Zen doesn't look at 1Password". It's still drawn, so you see why.

**Matching "this" to what you showed.**

- Parakeet's word timings (the same ones live words use) mark when "this", "that", "these", "those", "here", "there",
  "it" and "him/her/them" were said. Each is matched to the sample nearest 150 ms *before* the word (people point, then
  speak). If the pointer was moving fast then (over 1,500 pt/s), the nearest resting sample within 400 ms wins.
- No such word (just "what's that button for" said while showing, or "explain"), or a recognizer without word timings
  (Apple's fallback): the element the ring was on when you let go.
- Two or more such words over different elements ("compare this… with this") become `This (1)` and `This (2)`, in
  order. The same element twice is one.
- What goes into the context pack, as text, one line each:
  `Shown with the pointer (1): the "Export…" button in Keynote's toolbar, window "Q4 deck"` — kind, label, value for a
  field or a checkbox, the window, and for a browser the link's address.
- With no element (a canvas, a photo): a 320×320 crop centred on the ring, through the same capture path as
  screenshots, so it's redacted (§7) and listed in the thread's sent items (§7). Zen's own ring is never in the crop
  (`sharingType = .none`, and Zen's windows are excluded from every capture).
- Selected text under the pointer counts as the thing shown, ahead of the element.
- The engine gets one hint line: `The user showed things with the pointer; "this" means the shown item.` On "Just show
  me" this changes nothing: showing is looking.
- Log lines: `show: started`, `show: snapped to button "Export…" in Keynote`, `show: cancelled (key|escape|tap)`,
  `show: sent 2 items (1 crop)`.

### 9b. The flames (Gemini)

**Decided 2026-12-06 after the build: no flames.** The user turned the flame look down ("no flames please that sucks").
Show Zen draws the plain ring below (the Reduce Motion one: a 2 pt ring in Zen's accent around the pointer or the
control, with its caption) for everyone, with no sounds of its own; the "Flames" switch is gone. The flame timeline
stays in the code unused. The table below is what was built and set aside.

A new overlay, `ShowFlames` (`src/swift/guide/show-flames.swift`), on the same rules as every ring: one small
click-through panel just around the ring (never full-screen), `sharingType = .none`, non-activating, on the active
Space (also full-screen Spaces), and nothing running when it's gone. The timeline is a pure type, `FlameTimeline`
(`src/swift/guide/flame-timeline.swift`), so every frame is testable without a window.

| Moment | What you see | Timing |
| --- | --- | --- |
| **Ignite** (chord held 0.3 s) | A spark at the pointer, then 12 pixel flames burst outward to a 44 pt circle around it, each a 3-frame flicker sprite (ember red at the base, Zen's orange, a pale yellow tip, a 1 px dark outline so they read on white), with 4–6 single-pixel embers drifting up and out | 320 ms, ease-out; flames land staggered by 15 ms going clockwise |
| **Held** | The flames flicker in place at 10 fps (frame order shuffled per flame so they don't pulse together); the ring follows the pointer exactly, with no lag | Only while held; capped at 10 fps |
| **Snap** (pointer rests 120 ms on a control) | The circle morphs into the control's ring shape (`RingShape`, `RingLayout.ringRect`), flames spreading evenly along it; a small burst of 3 embers at the corners; a caption pill with the control's name, as in 2b | 140 ms |
| **Unsnap** (pointer leaves) | Back to the circle at the pointer | 100 ms |
| **Release** (sent) | The flames lean inward and shrink into a solid ring, one bright flash, then a single spark flies from the ring to the notch (the island's listening state takes it, as if Zen caught it) | 220 ms close + 380 ms spark |
| **Cancel** (a key, Esc, too short a hold) | The flames puff into 6 grey smoke pixels that fade | 180 ms |
| **Grey** (a password field or a never-look-at app) | The flames turn grey and still; the caption says why | 100 ms |

- **Reduce Motion:** no flames, embers, spark or smoke. A plain 2 pt ring in Zen's accent around the pointer or
  control, a 120 ms fade in and out.
- **Sound:** a soft "fwoomp" on ignite and a tiny chime on release, both through the existing sounds, both off in
  silent mode, on calls and with "Dictation sounds" off. Settings → Keyboard → "Flames" (on by default) chooses between
  the flames and the plain ring.
- **Size and cost:** the panel is at most 160×160 pt around a circle (a snapped ring of a big control grows it to that
  control plus 24 pt). Sprites are drawn once into a texture atlas at launch of the effect, then composited by Core
  Animation layers (no per-frame drawing on the CPU). Under 4% CPU while held, 0% within 1 s after release.
- **Multiple displays:** the panel moves to the display the pointer is on; the release spark flies to that display's
  notch (or the main notch when it has none).
- **VoiceOver:** "Showing Zen: Export button" when it snaps, announced once per element.
- A dev hook `flames x y [snap x y w h] [release|cancel]` drives it with no keys, for the harness and for recording a
  preview, and `FlamePreview.renderFrame(t:)` renders any frame of the timeline into a PNG.

### 9c. Wiring (Claude)

The router's new events in [controller.swift](../../src/swift/app/controller.swift): `.start(.show)` and
`.upgradeToShow` start listening as talk does plus the flames and the pointer trail; `.finish(.show)` sends the
request with the shown items in the context pack; `.discard` cancels both. The "Show Zen" switch and "Flames" in
Settings → Keyboard, the config fields (`show.isEnabled`, `show.isFlamesEnabled`, both default true, saved files only
grow), the What's new card line, and the shortcut sheet.

### Tests

Router (`tests/swift/show-chord-tests.swift`, a table of key events → router events, pure):

| # | Keys (time in ms) | Expected |
| --- | --- | --- |
| 9.1 | ⌥ down 0, ⌘ down 100, hold to 1500, both up | start(talk) → upgradeToShow → finish(show) |
| 9.2 | ⌘ down 0, ⌥ down 100, hold to 1500, up | start(show) → finish(show) |
| 9.3 | ⌥ down 0, ⌘ down 900 (already listening), up 2000 | start(talk) → upgradeToShow at 900 → finish(show) |
| 9.4 | ⌥⌘ down, Esc at 200 | discard (Force Quit dialog opens as normal) |
| 9.5 | ⌥⌘ down, D at 150 | discard, nothing drawn |
| 9.6 | ⌥⌘ down, H at 800 (after the flames) | cancel(key); the H goes through |
| 9.7 | ⌥⌘ tap 100 ms | discard |
| 9.8 | ⌥⌘ tap, tap within 300 ms | lock(show); next ⌥⌘ press → finish(show) |
| 9.9 | ⌥⌘ held, ⇧ down at 500 | still show (no dictation) |
| 9.10 | ⌥⌘ held, click at 600 | still show |
| 9.11 | ⌥⇧ (dictation) then ⌘ | stays dictation |
| 9.12 | Show switch off: ⌥⌘ held | plain talk is not started either (⌘ makes it a chord), nothing |
| 9.13 | Talk key right ⌘: ⌥ + right ⌘ | show; left ⌘ + ⌥ does nothing |
| 9.14 | Dedicated dictation key on (right ⌥), talk on left ⌥: left ⌥ + ⌘ | show; right ⌥ + ⌘ does nothing |

Pointer trail and "this" (`tests/swift/pointer-trail-tests.swift`):

- 9.15 "this" at 1.2 s, pointer resting on button A from 0.8 to 1.4 s → A.
- 9.16 "this" said 100 ms after the pointer left A for B → A (the 150 ms look-back).
- 9.17 Pointer moving 2,000 pt/s at the word → the nearest resting sample within 400 ms.
- 9.18 "compare this with this", A then B → This (1) = A, This (2) = B.
- 9.19 "this… and this" both on A → one item.
- 9.20 No pointing word → the element at release.
- 9.21 Apple's recognizer (no timings) → the element at release.
- 9.22 Selected text under the pointer → the selection wins.
- 9.23 A secure field under the pointer → never in the samples; grey; nothing sent but the words.
- 9.24 A never-look-at app → the same.
- 9.25 Sweep across five toolbar buttons in 300 ms → no snap until the pointer rests 120 ms.
- 9.26 600-sample cap: a 40 s hold keeps the last 30 s.
- 9.27 The context-pack lines for a button, a checked checkbox, a field with text, a link with its address, and a crop.
- 9.28 Timer and samples gone after release (weak reference check).

Flames (`tests/swift/flame-timeline-tests.swift`, pure):

- 9.29 Ignite: at t = 0 all flames are at the pointer; at 320 ms all are on the 44 pt circle; flame k lands 15 ms after
  flame k−1.
- 9.30 Held: each flame's frame index changes at 10 fps and no two neighbours show the same frame on the same tick
  more than a third of the time.
- 9.31 Snap: flames spread evenly along the control's ring (equal arc length ±1 pt) for a pill, a rounded rect and a row.
- 9.32 Release: all flames reach the ring by 220 ms; the spark's path ends at the notch of the pointer's display, and on
  a display without a notch at the main notch.
- 9.33 Cancel: 6 smoke pixels, all alpha 0 by 180 ms.
- 9.34 Reduce Motion: no flame, ember, spark or smoke elements at any t; a plain ring only.
- 9.35 Panel frame never over 160×160 for a circle, and always contains every flame and ember at every t (sampled every
  5 ms).
- 9.36 Rendered frames (light and dark wallpaper, white page, black page, photo) at ignite 160 ms, held, snapped, release
  110 ms and cancel 90 ms, saved as PNGs for a board, checked by eye.

Live (`Scripts/show-test.sh`, using the `flames` dev hook and synthetic ⌥⌘ events):

- 9.37 ⌥⌘ held 1 s over Finder's toolbar: `show: started`, `show: snapped to button …`, the panel's frame contains the
  button's frame.
- 9.38 Each of ⌥⌘Esc, ⌥⌘D, ⌥⌘H, ⌥⌘V pressed quickly: no `show: started`, the shortcut works (Force Quit window opens,
  then closed by the harness; Dock state put back).
- 9.39 Capture: the flames are not in Zen's screenshot, a `screencapture` of the whole screen, a ⇧⌘4 window capture, or a
  ScreenCaptureKit window share.
- 9.40 Crop: hold over a photo in Preview, say "what is this", check the crop's centre is the pointer and no flame
  pixels are in it.
- 9.41 CPU: 10 s held and moving, under 4%; 1 s after release, under 0.5%; `idle-test.sh` passes after.
- 9.42 End to end on both engines: ⌥⌘ over Keynote's Export button, "what does this do?" → the answer names Export.
  Over a Figma canvas shape, "what colour is this?" → the answer comes from the crop.
- 9.43 Full-screen Safari: the flames show on its Space.
- 9.44 Reduce Motion on: the plain ring only (`show: started (reduced motion)`).

**Done when** 9.1–9.36 pass, `show-test.sh` passes 9.37–9.44 on this Mac (a second Mac pending, as for the rest of the
phase), 9.42 works on both engines, and the flames look right on the board in both themes.

## 10. The whole document (1.2.x)

Find the actual document (the window's `AXDocument` path, the Finder selection, the browser page's full text through
accessibility), read it on the Mac (PDFKit for PDF, `NSAttributedString` for rtf/docx/pages-exported, plain text,
Markdown, CSV), split into sections, and for long documents send an outline plus the sections that match the question,
with a `read_document({ path, section })` tool for more. The island says "Read Q4-report.pdf, 38 pages." Tests on
fixture documents (a 38-page PDF, a docx, a 2 MB text file, a scanned PDF with no text → "This PDF is a scan; I can
look at the pages instead"), a section-picking table, and the never-look-at list applying to documents too.

## 11. A first run that does things (1.2.x)

Onboarding ([onboarding-view.swift](../../src/swift/onboarding/onboarding-view.swift)) ends in four real steps: hold
Option and say hi; ask "where's my Wi-Fi setting?" and watch Zen point; hold ⌥⌘ over the Wi-Fi icon and ask "what's
this?" to light the flames once; dictate into a practice box; hand Zen a small
job (a folder on the Desktop) and see the confirm card. Skippable, leaves a "Try these" card with six ideas,
replayable from Settings. Tests: onboarding-model transitions, skip at every step, replay, and a live first run on a
fresh `~/.pixelzen`.

---

## Done when (the whole phase)

- The fixture: at least 45 of 50 right on the first try, on each engine; the three ambiguous ones get a question.
- 0 stale rings across scroll, resize, move, Space change, display change, cover and close, on two Macs.
- 8 of 10 walkthroughs finished by first-time testers, including one with a detour.
- Rings and Zen's flight never show in Zen's screenshots, ⇧⌘4 or ⇧⌘5 window captures, Mission Control, or a shared
  window.
- No CPU while nothing is shown (idle at or below 0.5%); under 3% while a ring follows a control.
- VoiceOver reads the caption. Esc clears everything. With "Just show me" on, guidance works and nothing is ever
  clicked or typed.
- No password pixels in any screenshot path.
- Show Zen: ⌥⌘ never flashes or swallows an ⌥⌘ shortcut; what you showed reaches both engines; the flames are never in
  a capture; under 4% CPU while held.
- `./test.sh` green, TESTING.md's touched sections pass, the click test and the idle check pass.

## Status

| # | Package | State |
| --- | --- | --- |
| 1 | Show me, or do it | Built by ChatGPT, reviewed, wired (b8715c6) |
| 2a | `point_at` | Built by ChatGPT, reviewed, wired (b8715c6) |
| 2b | Ring, caption, arrow | Built by Gemini, reviewed, wired (c63c154) |
| 7 | Screen privacy | Built by Claude, wired (b8715c6, 5bb7ddb); live privacy-test.sh passes (5f61bbf: the Dock's full-screen window no longer refuses or blacks out every screenshot) |
| 8 | Harnesses | All run live on 2026-12-07 (see below); the 50-target fixture and the matrices on a second Mac pending |
| 3 | Flight | Built by a Claude agent (Gemini hit its quota), reviewed, 39 tests |
| 4a, 5 | Following, menus and Settings | Built by ChatGPT, reviewed, committed; point-test and settings-panes-test pass live (menus fixed in 71c1059: a fading-in menu no longer ends its ring) |
| 6 | Walkthroughs | Engine started by ChatGPT and finished by Gemini, card by Gemini (fe699f6); wired by Claude: island card and resting line, voice commands, `walkthroughEvent` re-prompts the engine, one journal file (`~/.pixelzen/walkthrough.jsonl`) cleared when the conversation changes rather than one per thread; walkthrough-test.sh passes live (notes for an ended task dropped quietly, 71c1059) |
| 9 | Show Zen with ⌥⌘ (plain ring, flames turned down) | Chord and trail started by ChatGPT and finished by Gemini, flames by Gemini (fe699f6); wired by Claude (`ShowZen`, word timings, shown lines and redacted crops with the request, Settings → Keyboard); show-test.sh passes live; sent items list for crops not built yet |
| 10 | The whole document | Built by Gemini (DocumentReader, picker, `read_document` for both engines); wired by Claude: a spoken question about the document in front takes an outline + matching sections (0.8 s patience), the island says "Read X, N pages.", the Threads window shows it as a note |
| 11 | First run | Built by Gemini (five skippable try-it steps, Try these card, replay in Settings → General); signals wired by Claude; live fresh-`~/.pixelzen` run pending |

### 1.2.0 (143), 2026-12-07

Shipped with these marked pending, as agreed. Run on this Mac (MacBook Air, macOS 26.3, Stage Manager on): `./test.sh`
(332 brain, 129 site, 1048 Swift) and every live harness: ring, show, point, walkthrough, document, privacy,
settings-panes, context, click (55 buttons), clipboard, hands-on, dictation, typing, island, problems, whats-new,
calls, muted, idle, task, answer-style, exit, settings-voice, voice-speed, mic, hear, echo and duck all pass.

Pending (people, a second Mac or hardware):

- The 50-target fixture on both engines; 0 stale rings on two Macs; 8 of 10 walkthroughs by first-time testers.
- A ring following a control measured 3.03% here against the 3% line (Zen beside it animates at 30 fps).
- Captures by ⇧⌘4/⇧⌘5, Mission Control and screen sharing (screencapture is clean); VoiceOver reading the caption;
  Reduce Motion (left off on this Mac).
- A fresh-`~/.pixelzen` first run; route-test (Bluetooth headphones) and dead-mic-test (a silent virtual input).
- "Hey Zen." said alone, then a pause: 3 of 16 wake-test rows miss (1.1.1 missed 6 on the same run), as before.
- Show Zen adds about 2–7 points over a plain ⌥ talk hold (listening itself is about 60% here); the 4% line
  predates knowing what listening costs.


## 1.2.1: finishing phase 2

Two pieces the roadmap lists that 1.2.0 doesn't have, and the checks this Mac can run that 1.2.0 shipped pending.
Branch `zen/1.2.1-finish`. ChatGPT builds P, Gemini builds L-app, Claude builds L-brain and the checks, then reviews
everything and integrates. Whoever runs out of quota hands back what they have; Claude finishes it.

**Disk.** About 3 GB free. Builders share one build folder (`swift build --scratch-path
/Users/harshapalegar/pixelzen/.build`), run only their own tests (`--filter`), and delete
`~/Library/Caches/swiftpm-testing-helper` after each `swift test` (it grows by about 425 MB per run).

### P. Following what has no accessibility (ChatGPT)

`point_at` with a coordinate and no element under it rings a 1×1 point in a window (`coordinateWindow`) and today
only checks that window is still there. Section 4b says how it should follow:

- `src/swift/guide/patch-tracker.swift`. `PatchMatcher` (pure, testable): a 96×96 pt grayscale patch around the
  target, normalised cross-correlation inside a search area around the last spot (±80 pt, coarse-to-fine so it
  stays cheap), a match ≥ 0.7 moves the target, below 0.7 for 3 frames in a row is lost.
- `PatchTracker`: captures only the target window (ScreenCaptureKit, `SCContentFilter(desktopIndependentWindow:)`,
  4 fps, grayscale, at most 1× scale) while the ring is up; stops the moment the ring ends. Window moves are free
  (the window's frame from the window server); content moves (Figma pan, a video, an image viewer scroll) come from
  the matcher.
- Wired into `RingFrameReader` for `anchor == nil` targets, so `TrackDecision` moves the ring. Lost → a new
  `RingEnding.moved` that fades the ring with the caption "It moved. Ask me again." Covered and minimized windows keep
  today's behaviour. No Screen Recording permission → today's behaviour, logged once.
- Logs: `patch: following window <id> at 4 fps`, `patch: lost (best 0.52)`.
- Tests (`tests/swift/patch-tracker-tests.swift`): recorded or synthetic frame sequences for pan, small zoom, cover
  (lost after exactly 3 frames), noise and a flat area (a patch with no detail ends at once rather than wandering),
  plus the ending's caption. CPU under 3% while following.

### L. What this thread sent

Every screenshot, zoom, window shot, Show Zen picture, document and dropped file Zen sent from a thread, listed in that
thread (time, kind, app, redactions): the start of the 1.6 ledger.

**Contract (both halves build to this).**

- `SentItem` (Swift `Codable`, TS zod): `{kind, app?, detail?, redactedFields, redactedWindows}`. `kind` is one of
  `screenshot`, `zoom`, `window`, `crop`, `document`, `file`. `app` is the app shown (or the document's app),
  `detail` a short human note ("Q4-report.pdf, 38 pages", the file name, "marks on"), `redactedFields` the number of
  password fields blacked out, `redactedWindows` the names of windows blacked out ("1Password").
- App → brain: `controlResult` gets `sent: SentItem[]` (left out when empty) for every result that attaches an image.
  `say` and `steer` get `sent` for what goes with the request: Show Zen pictures, the document in front, dropped files.
- The brain appends one line per item to `~/.pixelzen/sent.jsonl`:
  `{"at": ISO, "sessionId", "job"?, "kind", "app"?, "detail"?, "redactedFields", "redactedWindows"}`, under the
  conversation's session (Claude session id or Codex thread id) or the task's; items that arrive before a new
  conversation has its id wait for it.
- The app reads `sent.jsonl` for the thread on view; deleting a thread removes its lines.

**L-app (Gemini).** `SentItem`; filling it in `computer-control.swift` from the redaction `Plan` for `screenshot`,
`zoom`, `front_window` and `computer_batch` images; the request's items in `controller.swift` (`prepareShown` crops,
the document note, dropped files); encoding in `brain-bridge.swift`; `SentLedger` (parse, filter by session, delete a
session's lines); a "Sent from this thread" section in the Threads window ("Screenshot of Safari · 2 password fields
hidden · 14:02"). Tests in `tests/swift/sent-ledger-tests.swift`.

**L-brain (Claude).** zod fields in `protocol.ts`, `sent-ledger.ts` (append, wait for the session id), wiring in
`index.ts`, `control.ts`, `session.ts` and `codex.ts`; `sent-ledger.test.ts`.

### C. The checks this Mac can run (Claude)

`Scripts/a11y-test.sh` and friends, run on the dev build:

- **Esc** clears a ring, a walkthrough card and Zen's flight.
- **Just show me** (Read-only): `point_at` and a walkthrough work; `click`, `type` and `computer_batch` are refused,
  and no synthetic event reaches the test app.
- **VoiceOver** on: the ring's caption and each walkthrough step are announced (read back through AX).
- **Reduce Motion** on: no flight, just the ring and caption.
- **Captures**: a ring stays out of `screencapture -l <window>` (as ⇧⌘4 window mode and ⇧⌘5 use), Mission Control
  (screenshot while it's open) and a screen-sharing-style window capture (`SCScreenshotManager` of the ringed window).
- **First run** with a fresh `~/.pixelzen` (the real one moved aside and put back).

### Checkpoints

1. **CP1, plan.** This section, committed. Builders start in their own worktrees.
2. **CP2, builds land.** Each builder: builds clean, its own tests pass, `swift format lint --strict` clean, one
   commit. Claude reads every line of the diff, fixes, and merges.
3. **CP3, integrated.** `./test.sh` green (brain, site, Swift), tsc clean, format clean, dev build.
4. **CP4, live.** The new harnesses (patch-test, sent-test, a11y-test) plus the 1.2 ones that touch what changed
   (point, ring, show, privacy, walkthrough, document, idle, click) pass on the dev build.
5. **CP5, written down.** Results in this file and the roadmap; commit and push.

### 1.2.1 results, 2026-12-07

Built: P by ChatGPT (f8d53b0), L-app by Gemini (5665470), L-brain and the checks by Claude (4144f07); reviewed line by
line and merged. Fixes in review: a plain spot keeps its ring (it ended at once), a ring moves with its window without a
capture, documents the engine reads are listed (82cfd4d). Found live and fixed: `point_at` on a screen spot took the
Dock's see-through window as the one under it, so the ring never showed (also in 1.2.0); screenshots listed Stage
Manager's own overlays as blacked out (b1476f1); the patch capture is only the search area and a still picture is
sampled twice a second (5247808).

`./test.sh`: 339 brain, 129 site, 1073 Swift. Live on the dev build (MacBook Air, macOS 26.3, Stage Manager on):

| Check | Result |
| --- | --- |
| patch-test | point, pans (+60, −40 exact), window moves (+150 exact), lost ("It moved", best 0.36), plain spot stays, idle after 0.34% pass; following 4.28% (see below) |
| sent-test | screenshot under the conversation's thread, the password window named, the document, nothing for a request without a picture: pass |
| a11y-test | Esc clears a ring and a walkthrough's; VoiceOver hears the caption and "Step 1 of 3: Open About"; the ring is in no full-screen, window or Mission Control capture (differences 0.00, 0.00, 0.17); "Just show me" types nothing ("Zen's privacy setting is set to show only") and still points: pass 
| point, ring, walkthrough, privacy, document, click | all pass |
| idle | nothing on screen 0.33%, a waiting card 0.45%, a card over a task 0.45%, nothing redrawn: pass |
| show | all pass but the held-CPU row (7.2 points over a plain talk hold, as in 1.2.0) |

Still pending:

- ~~Following a picture costs 4.28% against the 3% line~~ and ~~Show Zen while held, 2–7 points over a plain talk
  hold~~: fixed by Gemini (f72345b, 83cc0a7, reviewed). Zen waiting by a ring, and the calm waiting cards, breathe and
  blink on Core Animation instead of a 30 fps SwiftUI timeline; a still picture skips the full search; Show Zen
  hit-tests only when the pointer has moved 6 pt (at most every 100 ms) or settled, caches the element, and stops its
  display link when still. Live: following 2.04% (limit 3%), Show Zen held 46.6% against 47.9% for a plain talk hold
  (limit +4 points); every patch and show row passes.
- The fresh-`~/.pixelzen` first run, and the people / second-Mac / hardware checks listed under 1.2.0.
