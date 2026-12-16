# PixelZen — Spec (mascot: Zen)

> Status: draft v0.1 (2026-11-25). Written spec-first (objective → behaviour → architecture → boundaries)
> before any UI or code. Next step: UI design in Paper, then the build following [PLAN.md](PLAN.md).
>
> **Naming:** the product and app are **PixelZen** (`PixelZen.app`, `PixelZen.dmg`). **Zen** is the mascot
> and the assistant's persona inside it ("Zen, what's on my calendar?").

## 1. Objective

**PixelZen is a voice-first AI assistant that lives in your Mac's notch.** Hold `fn`, say what you want, let go.
Zen, a small pixel mascot, comes out of the notch, does the task on your Mac (apps, files, browser, shell,
screen), and tells you when it's done. It runs on the user's own **Claude** (Claude Code) or **ChatGPT**
(Codex) subscription. Voice runs on **open-source models on the Mac**, so it never adds a cost. No PixelZen account and no backend: everything stays on the Mac.

PixelZen stops being a window manager and becomes this assistant. It stays Mac-only, and it is free and open source under the GNU AGPL v3 (AGPL-3.0-only, see `LICENSE` and `NOTICE`); third-party notices ship in the app.

### Who it's for
Mac power users who already pay for Claude Pro/Max or ChatGPT Plus/Pro and want an agent that can act on
their Mac without opening a terminal or a chat window.

### Success criteria (v1.0)
- Hold `fn` to a visible, listening Zen in **< 150 ms**. Release to the first agent step in **< 1.5 s** (on-device STT).
- The same request works with either engine, and you can switch with one click or by saying "use ChatGPT".
- 10 reference tasks pass on both engines (see §8).
- Nothing is deleted permanently without a spoken or clicked confirmation.
- Notched and non-notched Macs, multiple displays, and full-screen apps all work.

## 2. Relationship to Bol

[Bol](https://agentbol.com) (MIT) is the functional reference: ⌘J voice → Claude Code agent → spoken reply,
background tasks, computer-control tools, threads, memory, MCP, dictation. Zen **forks Bol's architecture
and code** (keeping the MIT notice and credit) and changes four things:

| | Bol | Zen |
|---|---|---|
| Surface | floating voice bar (HUD) | **notch-native island** with an animated mascot |
| Trigger | ⌘J press | **hold `fn`** (push-to-talk), release to send |
| Engines | Claude Code only | **Claude Code + ChatGPT (Codex)** behind one Engine interface |
| Voice | Claude voice endpoint / OpenAI / Noiz (cloud, some paid) | **open-source on-device models**: Parakeet / Whisper STT, Kokoro TTS, Silero VAD |
| Safety | permission checks fully off | **Trust levels**: Full / Ask for risky / Read-only, with confirm cards in the notch (default TBD) |

Kept from Bol: Swift app + Bun brain split, the JSON-lines protocol, background tasks, threads archive,
memory, MCP servers, Chrome control, the plug-in shape of voice providers (but not Bol's cloud providers), the "keep everything recoverable" safety prompt, and
self-updating DMG releases.

Removed from PixelZen: all window/session/space management (`PixelZen/Engine`, `Managers`, `Models`, and
most of `Services`). It stays in git history under the tag `windowmanager-final`.

## 3. Core experience

### 3.1 Notch states (the island)
The notch is a single `NSPanel` shaped like the hardware notch. It grows and shrinks with spring animation
between these states:

| State | Size (approx, on a 14" MBP) | What shows |
|---|---|---|
| **Dormant** | the notch itself (≈185×32) | nothing; clicks pass through. Optional: Zen's eyes blink in the notch every so often |
| **Peek** (hover) | 240×36 | Zen's eyes + engine dot + running-task count |
| **Listening** (fn held) | 420×110 | Zen awake with "ears", live waveform, live transcript |
| **Thinking / Working** | 420×96 | Zen thinking animation, current step ("Opening Safari…"), step count, elapsed time, Stop |
| **Confirm** | 420×150 | "Zen wants to move 14 files to the Trash" with Allow / Deny (and "always for this kind") |
| **Reply** | 460×auto (≤ 320) | answer text (markdown-lite), spoken aloud; auto-collapses after reading time |
| **Live activity** | 300×36 | compact: mascot left, task name + progress right, while background tasks run |
| **Expanded** (click / drag down) | 560×440 | chat thread with Zen, task list, engine switcher, text input |
| **Notice / Error** | 360×44 | "Stopped", "Microphone access needed" with a fix button |

**All text inside the island is set in a pixel font** (VT323, SIL OFL, which ships in the app and matches the Paper file), so the island reads as Zen's own voice. Settings and other windows stay in SF Pro.

Non-notched displays and external monitors get a **virtual notch**: a black pill flush with the top-centre of
the menu bar, so behaviour matches. Zen appears on the display with the mouse pointer.

### 3.2 Input
- **Hold `fn`** (default, can be changed): talk. Release to send. Release in under 0.3 s, or press `Esc` while holding: cancel.
- **`fn` + `Shift` held**: dictation mode. The transcript is pasted into the focused app (Bol's dictation), with no agent.
- **Double-tap `fn`, then hold**: hands-free lock, which keeps listening until `fn` is pressed again.
- **Click Zen / ⌥Space** (can be changed): type instead of talk (the Expanded state with focus in the input).
- **Follow-up window**: after a reply, Zen keeps listening for about 4 s without `fn` (can be turned off).
- **Drop files on the notch**: they are attached to the next request.
- **"Look at this"**: Zen takes a screenshot only when the request refers to the screen.

### 3.3 Zen the mascot
Zen is a soft **3D cloud** (sky blue → lilac → blush pink) with a **pixel-art face**. The pixel face is
the nod to PixelZen. The reference render is [assets/zen-mascot.png](assets/zen-mascot.png). The design
board is "01 · Meet Zen" in the Paper file "PixelZen — Zen in the Notch".
- **Body**: drawn live, not as a bitmap. Five overlapping lobes filled with one shared radial gradient
  (`#C9F3FF` highlight → `#5CCCF9` → `#7FAEF8` → `#C9A3F0` → `#FF72B8`), a soft specular highlight top-left,
  and a soft contact shadow. Built in SwiftUI `Canvas` / `Shape` so it can breathe, squash, and bounce out of the notch.
- **Face**: pixel sprites on a 6×8 grid per eye (white sclera, `#141A33` pupil, a 1-px glint), snapped to
  whole pixels. Moods are sprite swaps: `sleep`, `listen`, `think`, `work`, `speak` (the mouth follows TTS
  amplitude), `happy` (with pixel blush), `confused`, and `error`.
- **Engine**: Zen keeps its own colours on both engines. The engine shows as a small dot next to Zen: amber for Claude, mint for ChatGPT.
- **Personality**: calm, capable, dryly witty. It's inspired by movie AI butlers, but its name, voice, and look are original (no JARVIS name, voice, or likeness).

### 3.3b Desktop pet (optional)
Zen can leave the notch and live on the desktop, like a desktop pet.
- **Coming out**: drag Zen out of the notch, say "come out", or press **Pop out** in the expanded island. It falls with a squash and lands with a bounce. "Back to the notch" (right-click, or by voice) returns it.
- **Where it sits**: Dock, window title bars, or anywhere (Pet settings). It can wander, its eyes follow the cursor, it naps after 5 minutes of inactivity, and it gets dizzy when shaken. Clicks pass through everywhere except Zen's body.
- **Talking**: replies, confirm cards, and the listening transcript appear as **pixel-text speech bubbles** next to the pet, with the same actions as the island. A thought bubble shows the current task step.
- **Privacy**: it hides in full-screen apps and while you share your screen. "Speak up on its own" is off by default.
- **Implementation**: a borderless, transparent, non-activating `NSPanel` at `.floating` level, shaped to Zen's alpha so clicks pass through elsewhere. Window-edge perching uses the Accessibility window list (`CGWindowListCopyWindowInfo` for frames).

### 3.3c Brand surfaces
- **App icon**: a light, glassy squircle. Zen rises from the bottom edge, cropped by the squircle, so only the top of the cloud and its big glossy eyes show. There is no ledge: a clean crop. It comes in light, dark, and tinted variants. The menu bar glyph is the pixel eyes as a template image. The generator is `assets/icon-generate.py`.
- **DMG**: a sky-gradient background with pixel clouds and sparkles, "DRAG ZEN HOME", Zen perched on the Applications folder saying "IN HERE!", a pixel trail between the two icons, and a trust footer. An animated background loop: nap → wake → trail → bounce.
- **First launch**: a Dock bounce, then Zen flies up into the notch, the notch blooms with "HI, I'M ZEN.", and the onboarding window grows out of the notch. About 2.4 s and skippable. Reduce Motion turns it into a fade.

### 3.4 Engines
- **Claude**: Claude Agent SDK driving the user's installed Claude Code, signed in with their Pro/Max
  login. Same as Bol: no API key, no bundled Claude Code.
- **ChatGPT**: OpenAI **Codex** driven through `codex app-server` (JSON-RPC: streaming events, interactive
  approvals, and ChatGPT sign-in). The fallback is `@openai/codex-sdk`. It uses the user's ChatGPT Plus/Pro sign-in.
- One default engine is set in Settings. You switch per thread from the notch, or by voice ("ask ChatGPT…").
  A thread keeps its engine. Tasks inherit it.
- Model and effort can be picked per engine (for example Opus 5.5 / Fable 5.2; GPT-5.x-codex at medium or high).
- If an engine isn't installed or signed in, the notch says so and offers a one-click fix (install
  command, `claude` / `codex login`).

### 3.5 Doing things on the Mac
Both engines get the **same Zen toolset**, exposed as a local MCP server (so Codex can use it, not only Claude):
`screenshot`, `zoom`, `click` variants, `drag`, `scroll`, `type`, `key`, `open_application`,
`read_clipboard` / `write_clipboard`, `computer_batch`, `look_at_screen`, `start_task` / `message_task` /
`list_tasks`, `remember` / `recall`, `notify`, and `speak`. They also have the engine's own shell and file
tools, AppleScript/JXA, Chrome control (Claude in Chrome when you're on Claude; a Chrome MCP when you're
on ChatGPT), and the user's own MCP servers from `~/.pixelzen/mcp.json`. Both engines are given those servers.

### 3.6 Tasks
These come from Bol. Quick requests run in the thread. Long jobs become named **tasks** that run in their
own session. The notch shows them as a live activity, and Zen speaks up when one finishes ("Your
expense report's ready."). You can message or stop a task by voice or from the Expanded view.

### 3.7 Voice — open-source, on-device, no cost
Voice never calls a paid or cloud API. Every model is open source, runs on the Mac (Neural Engine and GPU
through Core ML / MLX), and works offline. Models are **downloaded on first run** (not bundled in the DMG)
into `~/Library/Application Support/PixelZen/models/`, checked against a SHA-256, and can be swapped in Settings → Voice.

| Job | Default model (licence) | Runtime | Size | Why |
|---|---|---|---|---|
| Speech-to-text, English | **NVIDIA Parakeet TDT 0.6B v3** (CC-BY-4.0) | FluidAudio (Swift, Core ML, Apache-2.0) | ~0.5 GB | very fast on the Neural Engine, accurate, streams partial text for the live transcript |
| Speech-to-text, other languages (Hindi, Kannada, …) | **Whisper large-v3-turbo** (MIT) | WhisperKit (Swift, Core ML, MIT) | ~0.6–1.6 GB (quantized/full) | ~100 languages; chosen automatically when the language setting isn't covered by Parakeet |
| Voice activity / end-of-speech | **Silero VAD** (MIT) | FluidAudio | ~2 MB | trims silence, powers the follow-up window and hands-free lock, cancels empty holds |
| Text-to-speech | **Kokoro-82M** (Apache-2.0) | Core ML / MLX port (FluidAudio or kokoro-coreml) | ~80–330 MB | natural voice for its size; English plus several other languages including Hindi; streams sentence by sentence so Zen starts talking quickly |

- **Zen's voice**: one curated Kokoro voice is the default, so Zen sounds the same on every Mac. Other Kokoro voices are optional.
- **Fallbacks**, still free and offline: Apple's on-device speech recognition and `AVSpeechSynthesizer`. They're used if
  a model is still downloading, fails to load, or the Mac is an Intel Mac (Core ML models are tuned for Apple silicon).
- **Removed from Bol**: the Claude voice endpoint and the OpenAI and Noiz providers (Noiz is deleted; OpenAI's code goes with M9). Nothing in voice needs an API key.
- **Silent mode** shows text only. System audio is ducked while Zen listens or speaks.
- **Budgets** (M-series): from releasing `fn` to the final transcript in < 300 ms for a 5 s utterance, and from a reply to the first spoken audio in < 400 ms.
- **Credits**: model and runtime licences are listed in About → Acknowledgements (CC-BY needs attribution for Parakeet).

### 3.8 Memory and threads
- `~/.pixelzen/memory/*.md`: durable facts, shared by both engines (written into Claude's auto-memory and into
  Codex's `AGENTS.md` in the Zen workspace).
- `~/.pixelzen/threads/`: every conversation and step, from either engine, in one normalized format. Shown in the Expanded view and the Threads window.
- Conversations go idle after 24 h (Bol's rule). Any thread can be continued later.

### 3.9 Trust levels (new)
| Level | Behaviour |
|---|---|
| **Full** (Bol default) | no prompts. The safety prompt still forbids permanent deletes |
| **Ask for risky** (Zen default) | shows a confirm card for deleting or trashing, sending messages or email, purchases or forms with payment, `sudo`, and git push/reset. Everything else runs |
| **Read-only** | looking, reading, and answering only. No changes to the Mac |

Claude uses the SDK's `canUseTool` hook. Codex uses app-server approval requests. Zen's own control
tools check the level themselves.

## 4. Architecture

```
┌──────────────────────── Zen.app (Swift, AppKit + SwiftUI) ───────────────────────┐
│ NotchController ─ NotchPanel (SwiftUI island, states §3.1) ─ MascotView           │
│ InputService: FnKeyMonitor (CGEventTap) · AudioCapture · VAD · STT (Parakeet/Whisper)│
│ Speaker: Kokoro TTS · AudioDucker · ModelStore  ComputerControl (AX, CGEvent, SCK)│
│ Settings · Onboarding · Threads window · Updater · Permissions                    │
│                 ▲ JSON lines over stdin/stdout (protocol v2, + engine field)      │
└─────────────────┼─────────────────────────────────────────────────────────────────┘
┌─────────────────┴──── zen-brain (Bun, compiled single binary) ─────────────────────┐
│ Router ─ Thread/Task manager ─ Engine interface                                    │
│   ├─ ClaudeEngine  (@anthropic-ai/claude-agent-sdk → user's Claude Code)           │
│   └─ CodexEngine   (codex app-server JSON-RPC → user's Codex / ChatGPT login)      │
│ Zen MCP server (localhost, token-auth): control, tasks, memory tools               │
│ Normalizer: engine events → {tool, text, result, task, approval} ; thread archive  │
└────────────────────────────────────────────────────────────────────────────────────┘
```

**Engine interface** (brain):
```ts
interface Engine {
  id: 'claude' | 'codex'
  status(): Promise<{ isInstalled: boolean; isSignedIn: boolean; account?: string; models: Model[] }>
  start(opts: { cwd: string; resumeId?: string; model: string; effort: Effort; tools: McpEndpoint }): Session
}
interface Session {
  send(input: { text: string; attachments: string[] }): void
  interrupt(): void
  events: AsyncIterable<EngineEvent> // tool | text | result | approvalRequest | sessionId
  approve(id: string, decision: 'allow' | 'deny' | 'always'): void
}
```

**Key platform choices**
- macOS **14+** (Observation, `SpeechAnalyzer` when available). Apple silicon and Intel. Universal DMG.
- Notch geometry from `NSScreen.safeAreaInsets` and `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`.
  The panel is a non-activating `NSPanel` at level `.mainMenu + 3`, with `canJoinAllSpaces`,
  `fullScreenAuxiliary`, and `stationary`. It only becomes key in the Expanded/typing state.
- `fn` detection: a listen-only `CGEventTap` on `flagsChanged` (`maskSecondaryFn`) plus Globe keycode 179.
  Onboarding checks `com.apple.HIToolbox AppleFnUsageType` and asks the user to set "Press 🌐 key to → Do
  Nothing", which avoids clashing with emoji or dictation.
- Permissions: Microphone, Speech Recognition, Accessibility, Screen Recording, Automation (per app, on demand).
- Voice models run in-process in the Swift app (FluidAudio + WhisperKit as Swift packages). The brain never handles audio.
- No API keys are needed. Engine logins are never touched by PixelZen.
- Data root: `~/.pixelzen/` (config, memory, threads, tasks, workspace, mcp.json, logs).

## 5. Project structure (as built in M0)

```
src/swift/                SwiftPM target `PixelZen` (from Bol): app/, hud/ (→ notch island in M1), audio/, speech-to-text/,
                          text-to-speech/, dictation/, control/, brain/, threads/, settings/, onboarding/, shortcuts/, core/
src/typescript/           Bun brain → single binary `zen-brain` (Claude Agent SDK today; engines/codex.ts in M6)
tests/swift/              Swift Testing suites
assets/                   entitlements, DMG art, icon renderer
site/                     launch site
docs/zen/                 SPEC.md, PLAN.md, mascot and icon assets
third_party/BOL-LICENSE   upstream MIT notice
```
New areas land as folders under `src/swift`: `notch/`, `mascot/`, `pet/`, `voice/` (model store) as milestones arrive.

## 6. Commands
```sh
./build.sh --install --run   # build app + brain, install to /Applications, launch
./test.sh                    # swift test + bun check + bun test + format check
./release.sh <ver> <build>   # universal, signed, notarized PixelZen.dmg (reads launch.env)
```

## 7. Boundaries
- **Always**: keep data local. Use the user's own subscriptions. Speak replies briefly. Make destructive actions recoverable. Credit Bol (MIT).
- **Ask first**: anything that sends, buys, posts, or deletes (at the "Ask for risky" level). Adding new permission requests.
- **Never**: run a PixelZen backend or telemetry. Use a paid or cloud voice API. Store or proxy engine credentials. Bundle Claude Code or Codex.
  Use API keys as the main path. Commit `site/config.js`, `launch.env`, `Config.plist`, or signing secrets.

## 8. Reference tasks (acceptance, run on both engines)
1. "Open my last Downloads PDF and summarise it."
2. "Set a timer for 20 minutes and turn on Do Not Disturb."
3. "Reply to this email saying I'll be there at 6." (screen-referenced, confirm card at the Ask level)
4. "Move all screenshots on my Desktop into a Screenshots folder."
5. "What's using my CPU right now?"
6. "Find flights to Bangalore next Friday in Chrome." (browser control)
7. "Make a 3-slide Keynote about our Q4 numbers from this spreadsheet." (background task)
8. "Remember I prefer window seats." then a later recall
9. "Turn on dark mode and set volume to 30%."
10. Hold `fn` and stay silent, then release: Zen cancels gracefully with no request sent.

## 9. Open questions / spikes
1. **Codex app-server** (expected to work; evaluate in M6): confirm that ChatGPT sign-in, interactive approvals,
   MCP server injection, and resume work headless from a bundled app. Fallback: `@openai/codex-sdk`.
2. **Default trust level**: to be decided later. Build all three levels, pick the default before M9.
3. **Voice models**: benchmark Parakeet v3 against Whisper turbo for accuracy on Indian-English accents, and decide whether the English default stays Parakeet. Also pick Zen's Kokoro voice.
4. **Typing focus in a non-activating panel**: is there a full-screen app edge case?

Resolved: holding `fn` works (proven by Wispr Flow-style apps). Naming: product PixelZen, mascot Zen.
