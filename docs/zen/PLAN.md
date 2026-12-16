# PixelZen — Implementation Plan (mascot: Zen)

Built from [SPEC.md](SPEC.md). Work goes in vertical slices: each milestone ends with something you can
run and demo, plus its own tests. Phase 0 (design) comes first, before any app code.

## Phase 0 — UI design in Paper ✅ (2026-11-25)
Paper file **"PixelZen — Zen in the Notch"**, 7 boards:
1. **01 · Meet Zen**: 3D cloud mascot with a pixel face, 8 moods, engine dots. The SVGs are in `assets/mascot/`, and `generate.py` regenerates them.
2. **02 · Notch states**: dormant, peek, listening, working, confirm, reply, live activity, error.
3. **03 · Expanded view**: engine switch, tasks, thread, composer.
4. **04 · Onboarding**: welcome, engine, permissions, the fn/Globe key, voice models and Zen's voice, first task.
5. **05 · Settings**: General, Engines, Voice, Shortcuts, Trust, Memory, Tools, About.
6. **06 · Threads window**: thread list, transcript with expandable steps, live task bar.
7. **07 · Other panels**: menu bar menu, dictation, hands-free, file drop, task done, virtual notch, engine limit, update, paused.

8. **08 · Desktop pet**: hero scene, coming out, listening, working, right-click menu, pet settings, behaviours.
9. **09 · Edge cases**: task detail, several tasks, engine signed out, offline, screen sharing, didn't catch that, models downloading, permission lost.
10. **10 · Website**: download page hero and features.
11. **11 · App icon**: Zen rising from the bottom edge, in light, dark and tinted, the size ladder, and the Dock check.
12. **12 · Install & first run**: DMG window, DMG animation, first-launch animation, onboarding micro-moments.

The rule is that all text inside the island and Zen's own windows uses the pixel font (VT323, SIL OFL, in the app and the Paper file). Small explanations use SF Pro.
**Exit**: you approve the designs, then tokens are exported into `DesignSystem/`.

## Phase 1 — Build

| # | Milestone | Done when | Main source |
|---|---|---|---|
| M0 | **Foundation**: tag `windowmanager-final`, remove the window-mgmt code, import Bol's Swift + brain, rename to Zen, `~/.zen`, build/test scripts green | `./build.sh --run` launches an empty menu-bar Zen and `./test.sh` passes | Bol `src/`, `build.sh`, `test.sh` |
| M1 | **Notch shell**: geometry (notch, virtual notch, multi-display), state machine, spring transitions, hover peek, click-through | You can cycle every state from a debug menu on a notched Mac and an external monitor | new `Notch/` |
| M2 | **Mascot v1**: pixel renderer plus 10 expressions and engine tint | A preview canvas shows every expression animating | new `Mascot/` |
| M3 | **Hold-fn push-to-talk + open-source STT**: event tap, gesture (hold/cancel/lock/shift), audio capture, Silero VAD, Parakeet (FluidAudio) with Whisper (WhisperKit) for other languages, Apple fallback, ModelStore first-run download | Hold fn, speak, and the live transcript appears; release and the final text lands in < 300 ms, offline | Bol `dictation/`, `audio/`; new `ModelStore` |
| M3b | **Kokoro TTS**: sentence-streamed speech, Zen's voice, mascot mouth follows audio, ducking, AVSpeech fallback | Replies are spoken offline, first audio in < 400 ms | Bol `text-to-speech/speaker.swift`, `audio-ducker.swift` |
| M4 | **Engine interface + ClaudeEngine**: port Bol's `session.ts`/`tasks.ts` behind `Engine`, normalized events, protocol v2 | A spoken request runs through Claude, the reply shows in the notch and is spoken | Bol `session.ts`, `brain-bridge.swift` |
| M5 | **Zen MCP server**: move the control/task/memory tools from the in-process SDK server to a localhost MCP server (token-auth) | Claude still controls the Mac through the new server, and an external MCP client can list the tools | Bol `control.ts`, `screen.ts`, `computer-control.swift` |
| M6 | **CodexEngine (ChatGPT)**: spike app-server first, then implement status/sign-in/run/resume/approvals and the event mapping | Reference tasks 1, 4, 5, 9 pass on ChatGPT | new `brain/engines/codex.ts` |
| M7 | **Trust levels + confirm card** (default level decided here): the policy engine, Claude `canUseTool`, Codex approvals, Zen tool gating | Task 3 shows a confirm card on both engines; Read-only blocks writes | new |
| M8b | **Desktop pet**: transparent pet panel, perching, bubbles, behaviours, pet settings | Zen pops out, sits on a window, and answers in a bubble; it hides while you share your screen | new `Pet/` |
| M8 | **Tasks, live activity, Expanded view, Threads window**: normalized archive across engines | Task 7 runs in the background, shows as a live activity, and its completion is spoken | Bol `tasks.ts`, `threads/` |
| M9 | **Onboarding + Settings**: permissions, engine detection/sign-in, Globe key check, voice model download with progress, shortcuts, MCP, memory | A fresh macOS user goes from first launch to their first task in < 3 minutes | Bol `onboarding/`, `settings/` |
| M10 | **Polish + release**: perf budgets (§1), accessibility (VoiceOver, Reduce Motion), updater feed, DMG, site copy, README/credits | All 10 reference tasks pass on both engines and the signed `PixelZen.dmg` is published | `release.sh`, `site/` |

Order of risk: the M6 Codex app-server evaluation and a voice-model benchmark (Parakeet vs Whisper on your accent,
Kokoro latency) should run **early**, in parallel with M1, so surprises show up before the UI depends on them.

## Testing
- Swift Testing for: notch geometry, the gesture state machine, protocol coding, trust policy, and the thread format.
- Bun tests for: engine event normalization (recorded Claude/Codex event fixtures), the MCP server, and the router.
- A manual reference-task checklist per engine at M6, M8, and M10.

## Risks
| Risk | Mitigation |
|---|---|
| Codex headless integration changes or is incomplete | keep the SDK fallback; gate tools on the Zen side |
| Model downloads (~1 GB) on first run | download in the background during onboarding with progress; Apple speech works until it finishes; resumable, verified |
| Open-source model quality on accents/languages | Whisper turbo as the second engine; per-language choice in Settings |
| The `fn` key is taken by macOS Globe behaviour | an onboarding check plus a different hold-key option |
| Running an agent without prompts on a personal Mac | the Ask-for-risky default, the recoverable-only safety prompt, a visible Stop at all times |
| Notch window glitches in full-screen apps or Stage Manager | an early M1 test matrix |
