# Screen control: plan (2026-11-27)

What goes wrong today, from Zen's own transcripts (Codex rollouts of Zen's ChatGPT threads, 2026-11-26/27; the
Claude engine has barely been used), and the fix for each, in the order they're done.

## What the transcripts show

| # | Problem | Evidence |
|---|---------|----------|
| 1 | **ChatGPT's clicks never worked.** It sends coordinates as strings (`["786","276"]`); the brain's schema rejects them by throwing, and Codex shows only "dynamic tool request failed". Every `left_click` and every `computer_batch` with a click failed. ChatGPT then guessed a scale (×1.633) and posted raw CGEvents from JXA. | 11 of 11 coordinate clicks failed |
| 2 | **Two screen-control systems fight.** Zen keeps Codex's own Computer Use, Browser and Chrome plugins. Inside Zen they fail ("Computer Use was not approved to use Google Chrome", "The browser access host is unavailable"), the user got a 5-minute loop of "how do I give you access", and their `::browser-complete{…}` markers reached the voice. | 2026-11-26 03:16–04:17 |
| 3 | **Screenshots in ChatGPT's script mode cost 2–4 extra calls** per thread: Codex hands the result to its `exec` scripts as one string (text, then a data URL), and the model tries `r.content`, `r.image_url`, `Object.keys(r)` before `image(r.slice(r.indexOf("data:image/")))`. | every new thread |
| 4 | **`ui_elements` doesn't see the page.** In Chrome it lists the toolbar, tab strip and bookmarks bar 2–4 times over and fills up before reaching the page; Netflix's "Continue Watching" row never appeared. | live: 92 controls, 0 from the page |
| 5 | **Pressing a control from an old list** acts on a stale element, and falls back to clicking where it used to be. | design |
| 6 | **`type_into` can type into the wrong app**: it focuses the field through Accessibility but sends keystrokes to whatever app is frontmost. | design |
| 7 | **Every step costs a model round trip** (2–4 s): press, then `ui_elements` again to see what happened. | Netflix: 14 calls |
| 8 | **The prompt contradicts itself**: ZEN_PROMPT recommends System Events clicks and keystrokes; FAST_PATHS forbids them. ChatGPT also follows the user's own AGENTS.md (lean-ctx tools Zen turns off) and tries Chrome's `execute javascript`, which Chrome blocks by default. | several turns |
| 9 | No menus, no way to see which control a screenshot shows. | design |

## Phases

### 0. A way to test it (done)
- Dev hook `control` and `Scripts/control-test.sh '<ControlAction JSON>'`: runs any action inside the running app
  (which holds Accessibility and Screen Recording) and prints the result, so every fix below is checked live.

### 1. ChatGPT can click
- Numbers given as strings are accepted everywhere: coordinates, regions, element numbers, scroll amounts, repeats,
  durations, volume.
- A call with bad arguments gets a tool result saying exactly what was wrong and what shape is expected, never the
  opaque failure. Same for an unknown tool.
- Tests for both.

### 2. One screen-control system: Zen's
- Zen's Codex process runs with Codex's Computer Use, Browser and Chrome plugins and the `computer_use`,
  `browser_use` and `in_app_browser` features off. (They stay on for the user's own Codex.)
- Spoken replies drop `::name{…}` directives and citation markers, whatever produced them.
- The ChatGPT prompt says the user's AGENTS.md is for their coding sessions: only Zen's tools exist here.

### 3. Screenshots ChatGPT can see
- Image results tell ChatGPT how to show them in a script: `image(r.slice(r.indexOf("data:image/")))`.

### 4. `ui_elements` sees the page
- Each control once (Chrome repeats whole subtrees).
- Browsers: the page's controls first; the browser's tabs, toolbar and bookmarks summed up in one line (their
  controls are listed when the filter asks for them, or with `scope: "browser"`).
- What's on screen first; controls scrolled out of view are counted ("12 more below") rather than listed, unless
  the filter matches them. The walk is limited by time (about a second), not by node count.
- Section headings appear as unnumbered context lines ("— Continue Watching for Harsha"), so a link's place on the
  page is clear.
- `filter` takes several words (`"brooklyn|continue"`) and matches values (a field's text) as well as labels.
- Zen's own windows are never the "front app": the app the user was in is.
- `scope: "menu"` lists the app's menu bar (File, Edit, View…) and their items, to press like any control.
- An open dialog or sheet comes first.

### 5. Acting reliably
- An element from an older list is checked before acting. If it's gone, the result says so ("the page changed:
  call ui_elements again") instead of clicking where it used to be.
- `type_into` and `key` bring the target app's window forward and check it has focus before typing; if it can't,
  nothing is typed.
- A control out of view is scrolled into view before a click fallback.
- After `press` and `type_into`, Zen waits for the window to settle (up to about a second) and returns what changed
  (new title or address, the focused field, a dialog) with the fresh list, so the next step needs no extra call.
- Typing into a field is checked: the field's text is read back and reported.

### 6. See and point together
- `screenshot` with `marks: true` draws a numbered box on each visible control from a fresh `ui_elements` list, so
  ChatGPT or Claude can look and then `press` by number, with no coordinates.

### 7. One clear prompt
- One "Using the Mac's screen" section for both engines, replacing the contradicting lines: scriptable (shell,
  `mac_control`, URLs) → `ui_elements` + `press` / `type_into` / `read_text` → screenshot (with marks) and
  coordinate clicks for what has no controls (canvas, video, games). Never synthesize clicks or keys from osascript,
  JXA, CGEvent or cliclick; don't use Chrome's `execute javascript`. Check the result before saying it's done.

### 8. Claude parity
- Claude gets the same tool changes (they're shared). Zen's tools load with the session where the SDK allows it, so
  Claude doesn't spend a ToolSearch step before its first screen action.

### 9. Proof
- Unit tests for argument coercion, directive stripping, the list's ordering, dedupe and filter.
- The harness on a local test page (links, fields, headings, a long list, a dialog) in Safari and Chrome.
- Live voice runs of the requests that failed: Netflix profile → Continue Watching; YouTube history → play; type a
  message into the ChatGPT app; click by coordinates on the second display. Latency per run from the log.

## Status (2026-11-28)

All phases built in the 1.0.9 (130) dev build; not committed yet.

| Phase | State | Checked by |
|-------|-------|------------|
| 0 Harness | done | `Scripts/control-test.sh`; dev hook `axTree` dumps a window's raw tree |
| 1 ChatGPT can click | done | `screen-control.test.ts`: `["786","276"]`, `"786, 276"`, `{x, y}`, batches as JSON text; schema is `items: number` |
| 2 One system | done | `codex features list` with Zen's overrides: computer_use, browser_use(_external), in_app_browser off; all plugins off; `forTheUser` tests |
| 3 Screenshots in scripts | done | ChatGPT showed the image on its first try |
| 4 `ui_elements` sees the page | done | Safari test page: headings, cards, fields, a dialog first, 200-row list cut to what's in view; Chrome: 38 browser controls instead of 92, kept to back/forward/reload/address/tabs |
| 5 Acting reliably | done | stale list refused; press reports what changed; `type_into` brought Safari forward and read back "brooklyn" |
| 6 Marks | done | `screenshot` with `marks: true`; `ScreenMarks` tests |
| 7 Prompt | done | one "Using the Mac's screen" section in FAST_PATHS_PROMPT; ZEN_PROMPT no longer suggests System Events clicks |
| 8 Claude | done | core screen tools carry `anthropic/alwaysLoad` (no ToolSearch step) |

Measured: the same request ("tick Autoplay and open Brooklyn Nine-Nine" on the test page) went from 14 tool calls in
51 s (ChatGPT re-checking a press that had worked, one check putting an Automation prompt on screen) to 3 calls in 14 s.
A press answers with the refreshed list in 0.5–1.4 s.

Learned on the way:
- Chrome reports its window's AX frame as the page area only (its toolbar sits above it), so nothing is clipped to the
  window frame, only to the displays, the page's viewport and scroll areas.
- Chrome refuses `AXUIElementCopyMultipleAttributeValues` for some elements: `read` falls back to one attribute at a time.
- Safari opened with `open -g` and never activated is quit by AppKit's automatic termination after a minute or two.
- A background app's menu items all read as disabled: "dimmed" is only shown for the app in front.

Still to check by hand: Netflix's profile picker and Continue Watching in Chrome, and a YouTube page (they need the
user's own Chrome and logins).
