# PixelZen on Windows and Linux

> Status: **approved** for phases 0 and 1, 16 December 2026. Phases 0 and 1 done on GitHub's runners, 17 December
> (results below). The **stop and decide** point after phase 1 is next. §12 lists the decisions still open.
>
> **Phase 0 and 1 results on CI** (public branch `zen/desktop`; real-machine tests still to come):
> - Brain: Linux 395 of 395, Windows 390 pass and none fail (the rest are Mac-only).
> - Voice: Parakeet transcribes 5 s of speech in 0.17–0.43 s on all three runners. Kokoro speaks "Done." in 210 ms
>   (Windows x64) and 311 ms (Windows ARM) on ONNX Runtime directly, against 0.9–1.2 s through sherpa-onnx.
> - Pill: shown and ready on Windows, X11 and Wayland layer-shell.
> - Windows control: every required check passes on x64. The runs found and fixed three things: Windows'
>   accessibility layer sends injected input of its own when Zen presses a control (now not a takeover); classic
>   edit fields ignore Ctrl+A (Zen selects with Ctrl+Home, Ctrl+Shift+End); the pill needs the page built in.
>   ARM runners can't bring the test window to the front, so those checks were skipped.
> - Linux control: GNOME, KDE and X11 pass. On X11, read text by its length ("to the end" read "").
> - Open, needs a real PC: physical keys, real audio, Notepad's text area (its document offers no UIA
>   patterns on the runner), Edge without forced accessibility (expected), Edge with it timed out once.
>
> Approving this retires the "Mac only. No Windows." rule in PRODUCT-ROADMAP §4, PIXELZEN-ROADMAP and SPEC §1.

## 1. The plan in short

- **The Mac app stays in Swift and doesn't change.** It keeps its code, releases and update feed.
- **One new app, in `desktop/`, serves Windows and Linux.** It is written in Rust with a web UI (Tauri 2) and runs the
  same brain as the Mac.
- **Windows ships first, then Linux.** Linux reuses the voice, UI, setup and updater, and needs its own control layer.
- **The first release does the core job:** hold a key, talk, Zen does it and answers, plus background tasks, dictation
  and confirm cards. On-screen pointing, sketching and the desktop pet come after.
- **Linux won't match the Mac everywhere.** Wayland stops apps from placing windows over others, reading where other
  windows are, or watching the keyboard. §6 says what that costs.

## 2. Where we start

| Part | Size | On Windows and Linux |
|---|---|---|
| Brain (`src/typescript`) | 17,100 lines with tests | **Reused.** It already compiles for Windows and Linux, x64 and arm64, with no changes (tried 16 Dec). It hasn't been run there. §5 lists what must change first |
| Swift logic with no Apple UI or system framework | 13,500 of 72,500 lines | Rewritten from the Swift, checked against the same cases (§8) |
| The rest of the Swift app | 59,000 lines | New code. AppKit, SwiftUI, Accessibility, Core Audio and ScreenCaptureKit exist only on Apple systems |
| Sign-in and licensing (`site/`) | — | Reused. Device ids are plain hashes and tokens are Ed25519. Wording says "Mac" throughout |
| Zen in the browser (`site/public/zen.js`) | 161 lines | A starting point for the mascot: same cloud, same pixel face |

The app and the brain talk in JSON lines over stdin and stdout (`protocol.ts`). The new app speaks that same protocol,
so conversations, both engines, tasks, memory, MCP and trust rules come with the brain.

## 3. Why Rust and Tauri

| Option | For | Against | |
|---|---|---|---|
| **Tauri 2: Rust + web UI** | One codebase for both systems. Rust reaches every system API we need. Small download. The site's Zen is already web code. [Handy](https://github.com/cjpais/Handy), an open-source push-to-talk app, uses the same stack with Parakeet v3 | WebKitGTK on Linux has [known graphics trouble, mostly on NVIDIA](https://v2.tauri.app/develop/debug/linux-graphics/) | **Chosen** |
| Electron | Same Chromium everywhere | Larger and heavier for an app that is always running. Still needs native modules for control and audio | Fallback for the UI if the Linux spike fails. The Rust core stays |
| Swift on Windows and Linux | Reuses the 13,500 lines | No AppKit or SwiftUI there, so the UI is new anyway, with few libraries | No |
| WinUI + GTK | Most native | Two more apps to keep in step with the Mac | No |
| Move the Mac to the new app too | One codebase | Throws away a working, tested app | No |

```
desktop/
  crates/zen-core/       turn and island state, config, brain process, sign-in, updates, quick commands, wake phrase
  crates/zen-voice/      microphone, silence detection, speech to text, text to speech, echo, ducking
  crates/zen-platform/   one interface: hotkey, capture, ui tree, input, clipboard, windows, volume, trash
      windows/  linux/   its two implementations
  app/                   Tauri shell: windows, tray, deep links, installer
  ui/                    island, mascot, settings, setup, threads (TypeScript)
tests/shared/            cases both the Swift and the Rust tests read
```

## 4. What ships when

**First** = first public release. **Later** = phase 7. **Limited** = see §6.

| Feature | Windows | Linux |
|---|---|---|
| Hold to talk, live words, spoken replies, follow-up listening | First | First; holding needs GNOME 48+, KDE Plasma 6 or X11 |
| Claude and ChatGPT, background tasks, memory, threads, MCP, skills | First | First |
| Zen's pill at the top of the screen, type to Zen, drop files | First | First; placement is limited on GNOME Wayland |
| Confirm cards and trust levels | First | First |
| Read, click and type in apps | First | First on X11; limited on Wayland |
| Screenshots, with password fields blacked out | First | First; limited on Wayland |
| Dictation into the focused app | First | First; asks permission once on Wayland |
| Lower other apps' sound while talking | First | First |
| Claude in Chrome (Chrome and Edge) | First | First |
| Sign-in, settings, setup, automatic updates | First | First |
| "Hey Zen", talking over Zen, echo removal | Later | Later |
| Show me (ring, flight, walkthroughs), sketch, brush | Later | Later on X11; not promised on Wayland |
| Desktop pet | Later | Later on X11 |
| Document reading from the front window | Later (attached files work from the first release) | Later |

**Supported at release**

- **Windows:** 11 on x64 and arm64. Windows 10 22H2 is best effort: Microsoft ended its support in October 2025.
- **Linux:** current Ubuntu LTS (26.04) and Fedora on GNOME, and KDE Plasma 6. Ubuntu 24.04 on an X11 session.
  Hyprland and Sway are best effort.

## 5. The brain (shared with the Mac)

| # | Change | Why |
|---|---|---|
| B1 | **Trust rules learn Windows and Linux commands**: `Remove-Item`, `ri`, `del`, `erase`, `rd`, `Clear-RecycleBin`, `reg delete`, `format`, `Start-Process -Verb RunAs`, `winget uninstall`, `pkexec`, `doas`, `apt remove`, `systemctl`, `gio trash`, encoded PowerShell | **A safety hole otherwise.** `classify` in `trust.ts` knows `rm`, `rmdir`, `unlink` and `trash`, and only for tools called Bash, run_shell or applescript. Claude Code on Windows [may use a PowerShell tool](https://code.claude.com/docs/en/setup), so `Remove-Item` would run without a confirm card |
| B2 | Prompts per system: PowerShell or the Linux shell in place of AppleScript, Recycle Bin, Start menu, key names | The prompts describe a Mac |
| B3 | Tools per system: `mac_control` and `open_settings_pane` get equivalents; tools a system can't do aren't offered | Otherwise the model calls tools that always fail |
| B4 | Leftover brains: Job Object on Windows, parent-death signal on Linux | Today's clean-up runs `/usr/bin/pgrep` |
| B5 | Deleted memory goes to the Recycle Bin or the desktop's trash | Today it is moved to `~/.Trash` |
| B6 | Finding `claude.exe`, `codex.exe`, npm shims, `%USERPROFILE%`; unwrapping `powershell -Command` as `/bin/zsh -lc` is today | Paths and quoting differ |

The app tells the brain its system with `ZEN_PLATFORM`; with none set, it's the Mac. **A snapshot test keeps the Mac's
prompt and tool list identical, byte for byte**, so none of this can change how Zen behaves on a Mac.

## 6. The two systems

| Job | Mac today | Windows | Linux |
|---|---|---|---|
| Talk key | Option or fn, event tap | Low-level keyboard hook. **Ctrl + Win** held, as in [Wispr Flow](https://docs.wisprflow.ai/articles/2612050838-supported-unsupported-keyboard-hotkey-shortcuts) (Fn never reaches Windows) | GlobalShortcuts portal, or XInput2 on X11. Super + Z proposed. `pixelzen --toggle` for any desktop's own shortcut settings |
| Read apps | Accessibility | UI Automation | AT-SPI |
| Press and type | AX actions, CGEvent | UIA patterns, then SendInput | AT-SPI actions, then the RemoteDesktop portal (libei), or XTest on X11 |
| Screenshots | ScreenCaptureKit | Windows.Graphics.Capture | ScreenCast portal + PipeWire, or X11 |
| Keep Zen out of its own screenshots | Window filter | `WDA_EXCLUDEFROMCAPTURE` | Hide Zen, capture, show it again |
| Password fields | AX secure fields | UIA `IsPassword` | AT-SPI password role |
| Lower other sound | Process tap | Per-app session volume | Per-stream volume (PipeWire/Pulse) |
| Speech models | FluidAudio on the Neural Engine | Parakeet v3, Kokoro and Silero through ONNX Runtime (the `ort` crate) on the CPU | Same |
| Sign-in return | `pixelzen://` | `pixelzen://` in the registry | `pixelzen://` desktop entry; the 6-digit email code always works |

**Windows, worth knowing**
- Zen can't type into apps running as administrator. It will say so.
- Lowered volumes are remembered by Windows. Zen writes down what it changed and puts it back, also after a crash.
- Ctrl + Win must not open the Start menu or leave a key stuck down.

**Linux on Wayland, worth knowing**
- An app can't put a window at a fixed place over others. KDE, Hyprland and Sway offer layer-shell for this. GNOME
  doesn't, so there Zen runs its pill through XWayland. Phase 1 has to prove that works.
- An app can't learn where other windows are. Zen presses controls by name, through AT-SPI, not by position. Numbered
  marks and the pointing ring may not be possible.
- **Password protection fails closed.** If Zen can't tell where a password manager's window is, it refuses the
  screenshot while one is open.
- Screen and input access is asked once and remembered, until the user revokes it.
- Some Chromium and Electron apps only show their controls once accessibility is switched on. Zen offers to do it.

**Voice without a Neural Engine.** People report int8 Parakeet v3 running about
[17 to 30 times faster than real time on desktop CPUs](https://github.com/groxaxo/parakeet-tdt-0.6b-v3-fastapi-openai), so
5 seconds of speech would take under 0.4 s. A laptop will be slower; phase 1 measures one. Echo removal uses LocalVQE,
which has [a C++ engine for the CPU](https://huggingface.co/LocalAI-io/LocalVQE) that we'd have to build for Windows
ourselves. Until then Zen doesn't listen while it speaks through speakers.

*Phase 1 result (16 Dec 2026, Apple M4, details in `desktop/spikes/voice/RESULT.md`):* Parakeet v3 int8 read 5 s of
speech in about 0.7 s and Silero VAD costs almost nothing. Kokoro int8 is about 5 times faster than real time on stock
ONNX Runtime, but slower than real time through sherpa-onnx's bundled runtime, so the app runs the models through `ort`
and does its own word-to-sound step. The word list alone drops words it lacks, such as "downloads"; ours never drops one.
Windows and Linux numbers still need the CI runners.

## 7. Packaging, signing and updates

| | Windows | Linux |
|---|---|---|
| Download | Installer per user, no admin needed, x64 and arm64. Microsoft Store as well | AppImage and `.deb`; `.rpm` next |
| Updates | Tauri's updater with its own signing key; the Store updates its own copies | AppImage updates itself; `.deb` installs tell you there's a new one |
| Feed | `update-windows.json` | `update-linux.json` |

- **The Mac's `update.json` is never touched.** A separate `release-desktop.sh` does Windows and Linux.
- **No Flatpak or Snap at first.** Their sandboxes get in the way of starting the user's own `claude` or `codex` and of
  controlling other apps.
- **Windows signing needs a decision.** Without a signature, SmartScreen warns everyone who downloads.
  - [Azure's signing service takes individuals only in the US and Canada](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/code-signing-options).
  - [SignPath's free signing for open source excludes projects with proprietary parts](https://signpath.org/terms), and
    the brain contains Anthropic's Agent SDK.
  - [The Microsoft Store signs apps for free, and individual accounts are free](https://learn.microsoft.com/en-us/windows/apps/publish/whats-new-individual-developer).
    Review could object to an app that controls other apps.
  - An OV certificate from a commercial authority works for direct downloads. It's a yearly cost and needs ID checks.
- **Licences.** Add the new models and libraries to `ACKNOWLEDGEMENTS.md`. espeak-ng (GPL-3.0) is not
  needed: sherpa-onnx 2.0 dropped it and our own word-to-sound step replaces it. Ship no espeak-ng data.

**Site and server**
- The download page offers the visitor's system first. `/download` keeps serving the Mac DMG, so old links work.
- A migration adds `platform` to activations. "Mac" becomes "computer" where it can be either, in the window, the
  emails and the error messages (87 lines in `site/` and `mail/` mention a Mac).
- The plan stays free with up to 10 computers at once, Macs included.
- People dashboard: a platform column.

## 8. Testing

- **Shared cases.** The Swift tests' inputs and expected results for wake phrase, quick commands, ending a conversation,
  spoken forms, dictation clean-up, reply format and trust go into `tests/shared/*.json`. Both apps must pass them.
- **CI on every change:** Rust, UI and brain tests on Windows x64, Windows arm64 and Ubuntu runners, plus the Mac suite
  when the brain changes. GitHub doesn't charge for standard runners on public repositories.
- **Control tests** drive a small test app on each system: list, press, type, stale control, password field, taking the
  mouse back, two displays at different scales.
- **Real machines for what CI can't show:** microphones, Bluetooth, holding the key, sleep and wake, NVIDIA on Linux.
- **The 10 tasks in SPEC §8**, reworded for each system, on both engines.

| Must hold before a public release | Windows | Linux |
|---|---|---|
| Key down to a listening Zen, 90% of the time | 150 ms | 200 ms |
| Key up to final words, 5 s of speech, mid-range laptop | 700 ms | 700 ms |
| Idle CPU | 0.5% | 0.5% |
| Reference tasks passed, per engine | 9 of 10 | 8 of 10 |
| Input to the wrong window, input after Stop, or a risky step with no card | 0 | 0 |

## 9. Phases

Times are my own working time and are rough. The calendar depends on real-machine tests, store review and testers.

| # | Phase | Done when | My time |
|---|---|---|---|
| 0 | **Brain on three systems.** B1–B6, shared cases, CI | Brain tests pass on all three; a scripted conversation runs on each; the Mac snapshot is unchanged | 2–3 h |
| 1 | **Prove the risky parts.** Small throwaway programs: the pill over a full-screen app, hold-to-talk, reading and pressing a control, a screenshot, Parakeet's speed. Windows 11, GNOME Wayland, KDE | A written result for each. **Stop here and decide** on Linux's promises and the UI framework | 3–4 h |
| 2 | **Voice loop.** Microphone, models, talk, brain, spoken reply, Stop, ducking | Hold, ask, hear the answer on both engines; speed targets met | 4–5 h |
| 3 | **The app.** Pill and Zen, confirm cards, tasks, typing, threads, settings, setup, sign-in, dictation | A new user goes from installer to a first answer with no help | 5–7 h |
| 4 | **Windows control.** UI Automation, input, capture, redaction, taking the mouse back | Control tests pass; 9 of 10 reference tasks on both engines | 4–6 h |
| 5 | **Windows release.** Installer, signing, updater, download page, emails, docs. Testers first, then everyone | An old build updates itself; a week of testers with no wrong-window input and no lost work | 3–4 h + a week |
| 6 | **Linux.** Portals, AT-SPI, X11, layer-shell, packages. Testers, then everyone | 8 of 10 tasks on GNOME and KDE; every limit stated in the app and on the site | 6–8 h + a week |
| 7 | **Catching up.** "Hey Zen" and echo removal, show me and walkthroughs, sketch, pet, documents | Each passes its Mac test list, system by system | 8–12 h |

Phases 0 to 5 come to about 21–29 hours of my work, and all eight to about 35–49. Work starts once 1.5.1 is committed,
because phase 0 changes the same brain files.

## 10. Risks

| Risk | What we do |
|---|---|
| GNOME Wayland can't show the pill properly | Phase 1 decides. Fallbacks: a small GNOME Shell extension, or an ordinary window opened by the shortcut |
| A destructive Windows command gets past the trust rules | B1 comes first, with a long list of cases; a shell command Zen can't parse asks |
| SmartScreen or antivirus flags an app that hooks the keyboard and controls others | Signed builds, the Store, and sending each build to Microsoft for checking before release |
| Speech is slow on older laptops | Measure in phase 1; offer a smaller model; show the live words |
| Three systems slow every release | The Mac releases on its own. Later features reach Windows and Linux when ready, with a public table of what works where |
| Claude Code or Codex behaves differently there | Both support [Windows](https://code.claude.com/docs/en/setup) and Linux; phase 0 tests the installed versions |

## 11. Not in this plan

WSL, ChromeOS, phones, Windows before 10, Windows on managed company PCs, a Mac rewrite, or any paid plan.

## 12. Decisions

| # | Question | Recommended |
|---|---|---|
| D1 | Drop "Mac only" and build this? | Yes, starting with phases 0 and 1, then look again |
| D2 | One Rust + Tauri app for both, Mac left in Swift? | Yes |
| D3 | Order? | Windows public, then Linux |
| D4 | Windows signing? | Store plus a paid OV certificate for direct downloads. Store only, if you'd rather pay nothing |
| D5 | Test machines? | A real Windows 11 PC and a Linux PC or a spare disk to boot. This Mac has 28 GB free and 16 GB of memory, which is tight for a VM, and a VM can't judge microphones or speed |

Costs: the OV certificate if chosen, and test machines if you don't have them. Nothing else here is paid.
