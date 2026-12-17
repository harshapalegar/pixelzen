# Controlling Windows: result

**Status, 16 December 2026: built, not yet run on Windows.** The self-test needs a Windows desktop: the CI job
(`.github/workflows/spike-windows.yml`) or a PC. Nothing below is proven on Windows until `results.json` from such a run
is linked here.

Shown so far, on a Mac: the code compiles for x64 and arm64 with no warnings (clippy), and the talk gesture, takeover gate
and display coordinates pass their 7 unit tests.

| Question | What the code does | Self-test |
|---|---|---|
| Hold to talk | Low-level keyboard hook on its own thread, gesture as a plain state machine; hooks renewed every 2 s, since Windows removes slow ones without a word | hold, tap, chord, hands-free, removal and recovery, worst delay |
| Reading and pressing | UI Automation with a cached, limited tree; every control checked again before it's used | list, press, set text, stale control refused, password never read |
| Typing and clicking | SendInput after checking the window in front; says so when the app runs as administrator | Unicode, chords, clicks, wrong window refused, administrator refused |
| Taking over | Own input is tagged; any other stops Zen | mouse and keyboard |
| Screenshots | Windows.Graphics.Capture, own windows left out, passwords blacked out | window, display, masks, times |
| Other apps' sound | Per-app volume, with a journal put back at the next start | lower, put back, new app, after a crash |
| The brain | Job Object; JSON lines in UTF-8 | replies, and gone when the job closes |

To settle before this goes in the app:
- The hook thread wakes every 15 ms, always. The plan wants 0.5% CPU at rest: the timer should run only while the keys
  are down.
- Renewing the hook every 2 s is heavier than it may need to be. Measure before keeping it.

## What only a PC shows
Run `cargo run --release --bin selftest -- --sound` with music playing, then by hand:
1. Hold Ctrl + Win, let go: the Start menu stays shut, and Ctrl and Win aren't stuck. Again with Win + L in the middle.
2. Two displays at different scales, one left of the main one: the click lands where it should on both.
3. Task Manager as administrator in front: typing is refused with the reason.
4. A Bluetooth headset connected while other sound is lowered: every volume comes back.
5. Sleep and wake, then hold Ctrl + Win.
6. Edge and Chrome already open: their pages list controls without a restart.
