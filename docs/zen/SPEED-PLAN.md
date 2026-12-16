# PixelZen speed plan (2026-11-27)

Goal: from the moment you stop talking to the moment Zen starts speaking, **under 2 seconds** for a quick reply
on either engine, and **under half a second** for simple Mac commands. Work goes in phases, biggest win first;
each phase ends with a number from the latency report, not a feeling.

## Status (2026-11-27)

Built and running in the dev build (1.0.9, build 130); `./test.sh` green (235 Swift, 18 brain, 33 site tests).

| Phase | State | Measured |
|---|---|---|
| 0 · Timing | done: a `turn N […]` line per request, `Scripts/latency-report.sh` | — |
| 1 · ChatGPT stays running | done, plus Zen-only MCP/plugin overrides (verified: lean-ctx, firecrawl, paper, node_repl, computer-use no longer start) | engine took a request in 0.02–0.05 s (was 2.8 s p50, 7.1 s worst) |
| 2 · Small conversations | done: idle compaction for ChatGPT, compaction after screenshot turns, a big thread compacted at launch, a request stops a compaction instead of waiting, 2 h idle rule with a carry-over note | 128K-token thread → 31K; "You're welcome" first word 14 s → 1.8 s |
| 3 · End of speech | done: Silero streaming VAD, 0.8 s pause (1.6 s mid-thought), words required first | live check pending (earbuds disconnected) |
| 4 · Speak while it's written | done, both engines | first sentence 0.18 s after the first word; first sound 0.59 s after it (Kokoro warmed at launch; 2.03 s before) |
| 5 · Talk over Zen | done: headphones with the Mac's mic (lid open), or a Bluetooth headset's own mic held through the turn (lid closed); ⌥ cut-ins carry what you heard; stop / wait / go on / say that again; empty cut-ins resume, two in a minute turn it off for 10 min | live check pending; speakers still need echo cancellation |
| 6 · Instant Mac commands | done: volume, media keys, dark mode, open app or site, time, date, battery, lock | "What time is it?" answered 5 ms after it was heard |
| 7 · Quick lane | done: ChatGPT `effort: low` per turn, Claude `applyFlagSettings` | Claude "Thanks!" at low: first word 0.99 s |
| 8 · Faster computer use | not started (Phase 6's executors aren't engine tools yet; no `read_screen_text`) | — |
| 9 · Feeling fast | partly: requests already go to the background with "On it"; the spoken step at 4 s isn't built | — |

**Corrected target.** ChatGPT (gpt-6.2-sol) needs 2.4–3.5 s to its first word even on a small, fresh thread, so its quick
replies land around 3–4 s after you stop talking, not 1.5 s. Claude's quick lane reaches ~1 s.

## Where the time went (before this plan)

Measured from `~/.pixelzen/zen.log` (77 turns, 26–27 Nov) and the app's own `--say` timing.

| Stage | Today | Cause |
|---|---|---|
| Hands-free: waiting to be sure you stopped | up to **5.0 s** | `sendAfterPauseSeconds = 5` ([config.swift:38](../../src/swift/core/config.swift)); Silero VAD is loaded but never used (`speechProbabilities` has no callers) |
| Parakeet final transcript | 0.12–0.17 s | fine |
| ChatGPT: getting ready for the turn | **2.8 s** median (1.4–7.1) | a new `codex app-server` per turn ([codex.ts:237](../../src/typescript/codex.ts)): initialize, account, model list, resume a 34 MB thread, start the user's 5 MCP servers and 13 plugins, one after another |
| ChatGPT: the model answering | **~14 s** for "You're welcome." | the thread had grown to 128K input tokens (75 screenshots since the day before) for a 17-token reply; ChatGPT has no compaction in Zen |
| Speaking starts | after the whole reply | Zen speaks on `result` only ([controller.swift:1439](../../src/swift/app/controller.swift)); the brain ignores streamed text ([session.ts:396](../../src/typescript/session.ts)) |
| Kokoro first sound | 0.08 s (short sentence), 0.32 s (5 s of speech) | fine once loaded (a cold load takes 9–19 s, done at launch) |

ChatGPT: median 12.7 s from "heard" to reply (66 turns). Claude, warm: short chat replies in 1.1–3.1 s.
"Turn the volume up" took 24 s; "play a song from my YouTube history" took 64 s.

## Targets

Estimates until Phase 0's report confirms them.

| Turn | Today | After stage A | After stage B | After stage C |
|---|---|---|---|---|
| ChatGPT quick reply, hands-free (you stop → Zen speaks) | ~22 s | ~5 s | ~2 s | ~2 s |
| ChatGPT quick reply, hold ⌥ (release → Zen speaks) | ~13 s | ~4 s | ~1.5 s | ~1.5 s |
| Claude quick reply, hold ⌥ | ~2 s | ~2 s | ~1 s | ~1 s |
| "Turn the volume up" | ~24 s | ~4 s | < 0.5 s | < 0.5 s |
| "Play X from my YouTube history" | ~64 s | ~40 s | ~35 s | ~15 s |
| Zen is saying the wrong thing and you cut in | you wait for it to finish (or hold ⌥, and it starts over without knowing what it said) | same | its voice dips at once and stops within ~0.5 s; the corrected answer starts ~1.5 s after you finish | same |

- **Stage A** (week 1): Phases 0–3. The plumbing.
- **Stage B** (weeks 2–3): Phases 4–7. Speaking early, talking over Zen, instant commands, a quick lane.
- **Stage C** (weeks 4–5): Phases 8–9. Faster computer use, and feeling fast while work runs.

---

## Stage A — the plumbing

### Phase 0 · Measure every turn (½ day)

- One summary line per turn in `zen.log`, keyed by the request's `seq`:
  `turn 42 [chatgpt, hands-free, 3 tools]: pause 0.8 · stt 0.12 · ready 0.0 · first word 1.1 · reply 1.6 · first sound 1.8`.
  - Swift records key release / end of speech, transcript ready, request sent, first audio buffer scheduled
    (`Speaker`).
  - The brain reports `ready` (engine accepted the turn) and `firstText` (first streamed text) as events, with
    milliseconds since the `say` arrived.
- `Scripts/latency-report.sh [turns]`: p50 / p90 per stage, per engine and per mode, from `zen.log`.
- **Done when:** the report runs on today's log (with the stages it has) and every stage shows up on a new build.

### Phase 1 · ChatGPT stays running (2–3 days) — saves ~2.8 s every turn

- `CodexServer` in the brain: one `codex app-server` for the brain's lifetime.
  - Started when the brain starts with ChatGPT as the engine, so the first request finds it ready.
  - `initialize`, `account/read` and `model/list` once; the account and model list are cached and refreshed on
    `account/updated` (or hourly).
  - The thread is resumed once per conversation (`thread/resume` with `excludeTurns: true`, so the history isn't
    sent back); every turn after that is only `turn/start`.
  - Notifications are routed by `threadId` / `turnId`; Stop uses `turn/interrupt` instead of killing the process.
  - If the process dies: pending requests fail with the current friendly error, and the next request restarts it
    (backoff 1 s, 5 s, 30 s, the same rule as the brain's own restarts).
- A Zen-only setup for ChatGPT: the user's personal MCP servers and plugins (lean-ctx, firecrawl, paper,
  node_repl, the bundled document plugins…) start on every turn today and add their tools to every prompt.
  Turn them off for Zen's process (`-c mcp_servers.<name>.enabled=false` from the names in `~/.codex/config.toml`,
  and `disabledPluginIds` on `turn/start`), keeping Zen's own tools and Chrome. **Spike first:** confirm with
  `mcpServer/startupStatus/updated` that they really don't start.
- Swift: holding the talk key sends a cheap `warm` command, so a crashed server is back before you finish talking.
- Tests: a fake app-server (a small Bun script speaking the JSON-RPC) for: three turns on one process, a restart
  after a crash, an interrupt mid-turn, an approval request.
- **Done when:** the report shows ChatGPT `ready` under 0.1 s for every turn after the first.

### Phase 2 · Keep conversations small (2 days) — the 14 s

- ChatGPT gets what Claude already has: compaction while idle before the prompt cache lapses
  (`armIdleCompact`, [session.ts](../../src/typescript/session.ts) — 54 min, 80K tokens), using
  `thread/compact/start`. Token counts come from `thread/tokenUsage/updated`.
- Both engines: also compact right after a turn that took screenshots, once Zen is quiet, so screen work doesn't
  ride along in every later reply. Lower Claude's idle threshold from 80K to about 40K tokens.
- A shorter idle rule: a new conversation after **2 hours** idle instead of 24 (setting), carrying a short
  "where we left off" note (the last three exchanges as text, no tool output) plus memory. Older threads stay
  in the Threads window and can be continued.
- **Done when:** the ChatGPT thread stays under ~40K tokens through a day of normal use, and a one-line reply
  on a long-running day takes under 3 s from `ready` to the reply.

### Phase 3 · Hear the end of speech in under a second (2 days) — saves ~4 s per hands-free turn

- Run Silero VAD while listening hands-free (follow-ups, talking from the menu): FluidAudio's streaming API
  (`makeStreamState` / `processStreamingChunk`, 4096 samples = 256 ms at 16 kHz) on the audio queue, fed from
  `PCMResampler`'s 16 kHz output.
- The rule in `checkEndOfSpeech` ([controller.swift:1127](../../src/swift/app/controller.swift)):
  - after speech, **0.8 s** of VAD silence sends it;
  - if the live preview's last word is a connector or filler ("and", "but", "so", "because", "uh", "um", "the",
    "to"), wait **1.6 s** instead, so a thinking pause isn't cut off;
  - Bluetooth mics keep their longer start-up grace;
  - if Silero isn't ready, the current level-based rule stays.
- Settings → "Send after a pause": Quick 0.6 s / Normal 0.8 s (default) / Relaxed 1.5 s, replacing the 5 s
  value. A stored 5 (the old default) moves to Normal.
- The Settings line "Silero VAD · ends hands-free turns" becomes true.
- Holding ⌥ is unchanged: letting go sends at once.
- Tests: the end-of-speech rule against synthetic VAD probability sequences (pause mid-sentence, pause after
  "and", a cough, Bluetooth start-up silence). Live: `Scripts/mic-test.sh` with `say` sentences that contain pauses.
- **Done when:** the report's hands-free `pause` stage is under 1.0 s p50, with no cut-off sentences in a
  20-turn hand test.

---

## Stage B — speak early, let you cut in, skip the AI when it isn't needed

### Phase 4 · Speak while the answer is still arriving (3–4 days) — saves 0.5–2 s

- Brain:
  - Claude: `includePartialMessages: true`; text deltas from `stream_event` are sent as
    `{ type: 'textDelta', text }` for the foreground conversation.
  - ChatGPT: `item/agentMessage/delta` sent the same way. When an `agentMessage` carries `phase`, commentary is
    skipped (the protocol says it isn't always set).
- Swift: `Speaker` takes a growing text. A sentence is synthesized the moment it completes (Kokoro: 0.08–0.3 s)
  and plays while the next is still being written. Ducking and the mascot's mouth start with the first sound.
- When `result` arrives, only the part that hasn't been spoken yet is said. Nothing is said twice.
- **Decision:** a short line before a tool call ("Opening YouTube…") gets spoken too, as a progress update, at
  most one every 5 s. The prompt already asks for no narration, so this is rare.
- **Done when:** the report shows `first sound` within 0.4 s of `first word` and no doubled speech in 20 turns,
  including turns with tools.

### Phase 5 · Talk over Zen (4–5 days, plus a 1–2 day spike) — stop a wrong answer, get the corrected one

You start talking while Zen speaks. Zen stops and treats what you said as a change to the request. Then it answers
again with the change, knowing what you'd already heard.

**Today:**
- Holding ⌥ while Zen speaks stops it (`startPushToTalk`), but the new request goes out as a fresh turn, and the AI
  doesn't know it was cut off or what you'd heard.
- The mic is closed while Zen speaks, so talking without the key does nothing.
- A spoken "stop" runs `stopEverything` plus `stopTasks`, so it also stops background tasks.

**1. Hearing you over Zen's own voice.** Needs Phase 3's streaming VAD.
- The mic stays open while Zen speaks; Settings → Interrupt by voice.
- A ~1 s rolling buffer keeps the start of what you said, so the first words aren't lost.
- **Headphones (wired, AirPods, WH-1000XM5):** Zen's voice doesn't reach the mic, so the VAD alone is enough.
  - Bluetooth headphones: opening their mic puts them in call mode, which makes Zen's voice sound worse while it
    speaks.
  - **Spike:** with the lid open, listen for interruptions on the Mac's own mic and keep the headphones in music
    quality. With the lid closed, use the headset mic.
  - This bends today's one-mic rule (`MicrophoneCheck.listeningMic`), so decide it after trying both on the XM5.
- **Speakers:** the mic hears Zen. **Spike:** two ways to tell your voice from Zen's.
  - (a) Apple's voice processing (echo cancellation) on the built-in mic with built-in speakers. Playback (now its
    own `AVAudioEngine` in `Speaker`) and capture (`MicInputUnit`) would have to share one voice-processing unit.
    1.0.7's headset trouble came from voice processing, so keep it to the built-in mic and speakers.
  - (b) Compare words: the live preview's words are matched against the sentence Zen is saying. Words that match
    are echo; other words are you.
  - Until one works, Interrupt by voice stays on headphones only.

**2. Stopping without false alarms.**
- **Soft stop:** the moment the mic level jumps, Zen's voice dips to ~30% (under 0.1 s).
  - If the VAD confirms speech lasting ~0.5 s or more, Zen stops: the playing sentence ends and the rest is dropped.
  - If it was a cough, a door or a short "mm-hmm", Zen's voice comes back and carries on.
- **Backchannels** ("yeah", "okay", "right", "mm-hmm") on their own don't stop Zen. They're checked by running
  Parakeet on the snippet (0.1 s).
- **Stop words** stop Zen at once, however short.
  - "Stop" or "never mind" while Zen is speaking stops only the speech, not tasks.
  - "Wait" or "hold on" pauses it; "go on" carries on from that sentence.
  - "Say that again" replays it locally, with no AI.
- Other people talking or a TV in the room will sometimes stop Zen. "Go on" brings it back.
- Track false stops in the latency report.

**3. Answering again with the change.**
- What you said ends with Phase 3's end-of-speech rule, then goes to the brain with what Zen had already said.
  `Speaker` knows which sentence was playing, so it can split the reply into heard and not heard.
- Protocol: `say` gets `interrupted: { heard, unheard }`. The brain puts a short note before your words:
  `[You were cut off. The user heard: "…". They didn't hear: "…".]`
- `ZEN_PROMPT` gets one line: when the user cuts in, take what they said as a correction or a new direction for the
  last answer, and give the updated answer; no apology, no repeating what they already heard.
- Same conversation, same thread. With Phases 4 and 7 the corrected answer starts about 1.5 s after you stop
  talking.

**4. Cutting in while Zen is still working.** Holding ⌥ while it thinks steers the running request instead of
queueing a new one.
- ChatGPT: `turn/steer` adds your words to the active turn. It needs Phase 1's long-running server.
- Claude: your words are pushed into the running session. **Spike:** check whether Claude Code reads them at its
  next step. If not, interrupt and resend the original request with your change.
- Talking without the key while Zen works would keep the mic open for whole tasks. That's left for later, as an
  opt-in.

**Tests:**
- Unit tests for the interruption state machine: soft stop then stop, soft stop then resume, backchannels, stop
  words, splitting heard from unheard by sentence.
- Unit tests for the brain's note, ChatGPT steering against the fake app-server, and Claude's interrupt-and-resend
  fallback.
- Hand tests in TESTING.md: XM5, AirPods, built-in speakers, music playing, someone else talking.

**Done when:**
- Zen's voice dips within 0.1 s and stops within 0.5 s of you starting to talk.
- In 20 interrupted replies, 20 corrected answers take your change into account.
- At most one false stop in 20 replies with music or a conversation in the background.

### Phase 6 · Instant Mac commands, no AI (3–4 days) — under 0.5 s, no usage spent

- `QuickCommands` in Swift: a phrase matcher over the final transcript, extending the existing `Intent` checks
  ([controller.swift:1806](../../src/swift/app/controller.swift)), plus an executor.
- First set:
  - volume up / down / set / mute;
  - play / pause / next / previous;
  - dark mode on / off;
  - open an app;
  - open a website by name;
  - timers (a countdown in the notch, a sound at the end);
  - time, date, battery;
  - lock the screen.
- Zen confirms in a few words ("Volume's at 60."), spoken by Kokoro.
- Anything that doesn't match exactly goes to the engine, as today. "Turn up the volume and message Priya" is not a
  quick command.
- The engine is told what happened, so the conversation stays consistent: Claude through the existing `notes`,
  ChatGPT through `thread/inject_items`.
- The same executors become tools for both engines in Phase 8, so the AI stops clicking System Settings to change
  the volume.
- Tests: a table of phrases → command or "goes to the engine", including near-misses.
- **Done when:** every phrase in the table runs in under 0.5 s from release, offline.

### Phase 7 · A quick lane for chat (2–3 days) — about halves quick replies

- Each request is classed as **quick** (chat, a short question, no action words like open, play, send, find, move,
  make, search, book, write, email) or **work**. Simple rules first; Apple's on-device model (macOS 26) can take
  over the routing later.
- Quick turns:
  - ChatGPT: `turn/start` with `effort: 'low'`, same thread.
  - Claude: `applyFlagSettings({ effortLevel: 'low' })` for the turn, back after.
- Work turns keep the Settings effort.
- **Decision:** this changes the "never below medium" rule in [constants.ts](../../src/typescript/constants.ts), for
  quick turns only.
- **Check with the report:** that changing effort mid-thread doesn't cost more in lost prompt cache than it saves.
  If it does, give Claude quick turns their own warm session instead.
- **Done when:** quick replies are under 1.5 s p50 from release on both engines.

---

## Stage C — faster work, and feeling fast while it runs

### Phase 8 · Faster computer use (1–2 weeks, ongoing) — each avoided screenshot saves 3–8 s

- Direct tools for both engines, so common jobs don't need screenshot → think → click loops:
  - Phase 6's executors (volume, media, appearance, open app or URL, timers);
  - URL recipes (a YouTube search opens `youtube.com/results?search_query=…`);
  - AppleScript recipes for Music, Spotify, Mail and Calendar;
  - running a named Shortcut.
- `read_screen_text`: the front window's text through Accessibility, no image. Tried before a screenshot when the
  job is reading, not clicking.
- Prompt: prefer direct tools and Chrome's page tools; a screenshot is the last resort.
- Measured on the reference tasks (SPEC §8) plus "play a song from my history", "open my Gmail", "reply on X".
- **Done when:** those tasks take half as long as today, at equal success.

### Phase 9 · Feeling fast (2 days)

- At key release: a soft sound and the mascot's "got it" face within 50 ms.
- No reply after 4 s: the current step shows and is spoken once ("Searching your YouTube history").
- No reply after ~10 s: Zen moves the work to the background ("I'll tell you when it's done") with the existing
  `sendToBackground`, and you can talk again.
- **Done when:** nothing goes quiet for more than 4 s without saying what it's doing.

---

## Decisions needed

1. **Idle rule:** a new conversation after 2 hours idle (with a carry-over note), instead of 24 hours? (Phase 2)
2. **Progress lines:** speak a short "Opening YouTube…" line when one streams in before a tool call? (Phase 4)
3. **Low effort for chat:** allow it for quick turns only? (Phase 7)
4. **Zen's ChatGPT tools:** turn off all personal MCP servers and plugins except Chrome? (Phase 1)
5. **Interrupt by voice, default:** on with headphones only until the speakers spike passes, then on everywhere?
   (Phase 5)

## How each phase ships

Phase → `./test.sh` → latency report before and after (attach both to the commit message) → click test →
`./release.sh`. A phase that doesn't move its number gets looked at before the next one starts.

---

# Round 2 (planned and built 2026-11-27)

## Status

Built into the 1.0.9 (130) dev build; `./test.sh` green (242 Swift, 23 brain, 33 site tests).

| Step | State | Measured |
|---|---|---|
| R1 bench + per-step timing | done: `Scripts/voice-bench.sh`, a `steps:` line per work request, a work section in the latency report | — |
| R2.1 point ChatGPT at the fast tools | done: `FAST_PATHS_PROMPT` for both engines (URL recipes, no osascript clicks or display math), `CODEX_TOOLS_PROMPT` rewritten | — |
| R2.2 element tools | done: `ui_elements`, `press`, `type_into`, `read_text` (Accessibility; Chrome's page tree switched on) for both engines | Chrome's front window listed in **0.2 s** (150 controls) |
| R2.3 screenshots | already did it: they follow the front window's display and name the others; the 40 s came from the model mixing in its own clicks (fixed by R2.1) | — |
| R2.4 direct tools | done: `mac_control` (volume, media keys, dark mode, open URL or app), Shortcuts by `shortcuts run` | — |
| R2.5 a model for computer-use turns | not switched: switching models mid-thread grows the context (below); revisit with whole-thread choices | — |
| R3.1 warm the cache | done: a throwaway turn when you press the talk key after 5 quiet minutes, undone (`thread/revert`) before your request; a thread resumed at launch counts as cold | on a cold thread: first word **1.85 s** after the warm-up vs 5–6 s without |
| R3.2 smaller fixed prompt | Claude: `strictMcpConfig` (only Zen's servers, `~/.pixelzen/mcp.json` and Claude in Chrome). ChatGPT: dropped, because Codex's ~15K base instructions are already cached across all threads | Claude: 102 → 43 tools, first word **3.0 → 1.7 s** |
| R4.1 + R4.2 start early | done: a finished-sounding sentence ("?" / ".") is sent after **0.35 s** of silence while Zen keeps listening; kept if the final transcript has the same words, dropped (and its replies ignored) if you said more | live check pending (needs a mic) |
| R5 first sound sooner | done: the output wakes when the engine takes the request; the first clause is spoken at a comma; Zen's common short lines are ready-made audio | reply → first sound **0.27–0.29 s** (was 0.6) |
| R6.1 faster model for quick turns | measured, not adopted: luna kept the cache (first word 1.45–1.67 s vs 1.9–2.0) but grew the thread from 34K to 50.6K tokens, which every later request pays | — |
| R6.2 small talk on the Mac | done, behind availability: Apple's on-device model answers "thanks", "how are you"… in ≤ 2.5 s or the engine does; weak-linked, so macOS 14/15 still open | Apple Intelligence is off on this Mac, so unmeasured here |
| R7 headsets | done: with the lid open and Bluetooth headphones as the default input, the Mac's own mic listens; lid closed already holds the headset mic through the turn | — |
| R8 spoken progress | done: after 4 s of work, one plain line ("Looking at your screen."), then at most every 12 s | heard in the element test at ~6 s |
| R9 the glow | done: Paper frame "07b · Using your screen"; Core Animation glow per display, click-through, `sharingType = .none`, Esc stops the work | the window appeared at level main menu + 2, sharing state 0 |
| Also found | a ChatGPT thread only gets Zen's tools when it starts: threads started with an older tool set are replaced (with a carry-over note), tracked in `~/.pixelzen/codex-tools.json` | — |

Bench after round 2 (`Scripts/voice-bench.sh`, warm thread, typed so no pause/STT): engine 0.02–0.04 s · first
word 1.7–3.1 s (ChatGPT itself) · voice 0.27–0.29 s · "what time is it" / "how much battery" answered on the Mac.

Round 1 took the plumbing out of the way. What's left is the model itself, cold caches, and computer use. Measured on
this Mac before planning:

| Where | Now | What the data says |
|---|---|---|
| A quick ChatGPT reply, warm | ~3.5–4.5 s from end of speech to first sound | pause 0.8 · stt 0.1 · engine 0.03 · **first word 1.8–3.1** · first sentence 0.2 · voice 0.6 |
| The first request after a quiet spell | 6–11 s | a fresh thread is 21–27K tokens of Codex's own prompt and tools; cold, the first word took **4.5–10 s** (warm: 1.3–2.1 s) on every model tried |
| "Play the F1 song from my YouTube history" | 78 s | ~14 model calls at 2.1–3.6 s each; **~40 s lost on display geometry** (two external displays, lid closed) and a raw CGEvent click through `osascript` (17.8 s); then the Computer Use plugin's element tools (`cua.getApp` → `getAXState` → `click(id)`) did it in 3 steps. Zen's prompt tells ChatGPT to use that plugin only as a last resort |
| Models (low effort, warm) | gpt-6.2-sol 1.9–2.0 s · gpt-6-luna 1.3–1.5 s · gpt-6.1-terra 1.9–2.1 s | the "Fast" (priority) tier made no clear difference in a small sample; switching models mid-thread probably loses the cache (untested) |
| End of speech | 0.8 s pause | Apple's live words already carry punctuation (`addsPunctuation`), so a finished "?" or "." is visible |

## Targets (estimates until measured)

| Turn | Now | After round 2 |
|---|---|---|
| ChatGPT quick reply, warm | ~3.5–4.5 s | ~2–2.5 s |
| ChatGPT quick reply after a quiet spell | 6–11 s | ~2.5–3 s |
| Claude quick reply | ~1.5–2 s | ~1 s |
| Small talk ("thanks", "how are you") | ~3.5 s | ~0.5 s, on the Mac |
| "Play X from my YouTube history" | 78 s | ~15–20 s |

## R1 · Measure it the same way every time (½ day) — first, so every other step proves itself

- `Scripts/voice-bench.sh`: the same eight requests (two chat, two questions, two quick commands, two computer-use)
  sent through the dev hook (`com.pixelzen.app.say`, `instant`), then the latency report for just those turns. Run
  before and after each change; it costs a few small requests.
- Per-step timing for work: one line per request, `task: 9 steps · model 24.1 s · tools 3.2 s · longest step …`,
  from the brain's tool events.

## R2 · Computer use in fewer, faster steps (1–2 weeks) — the biggest absolute win

1. **Point ChatGPT at the fast tools (hours).** Rewrite `CODEX_TOOLS_PROMPT`:
   - prefer the Computer Use plugin's element tools (`cua.getApp` → `getAXState` → `click`/`type` by element) and
     `cua.getTab` for Chrome pages;
   - take screenshots to look, not to aim;
   - never click through `osascript` or CGEvent;
   - never work out display coordinates.
2. **Zen's own element tools, for both engines (3–5 days).** Claude needs them too.
   - `ui_elements(app)` returns a short numbered list of the front window's buttons, fields and links with their
     labels, read through Accessibility.
   - `press(element)`, `type_into(element, text)` and `read_text(app)` act on that list.
   - No images and no coordinates: few tokens, and it works on any display.
3. **Screenshots that don't confuse.** By default, capture the display with the front window. Name the display in the
   result, and give coordinates in that image only.
4. **Direct tools.** Phase 6's executors (volume, media, dark mode, open app or URL) become tools for both engines.
   Add URL recipes (YouTube search and history, Gmail search, Maps directions) and running a named Shortcut.
5. **A model for computer-use turns.** Measure per-step time on gpt-6.1-terra ("built for computer use") against
   gpt-6.2-sol; switch only if it's faster at equal success.
- **Done when:** the reference tasks and "play X from my history" take half the time or less at equal success
  (R1's bench).

## R3 · Never start cold (2–3 days, measure as you go) — the first request after a pause

1. **Warm the cache while you talk.** When the talk key goes down and the thread has been quiet over ~5 minutes, run
   a throwaway turn on an ephemeral fork of the thread (`thread/fork`). It has the same prefix, so the server caches
   it, and your real request a few seconds later starts warm. It costs one tiny request per quiet spell.
2. **A smaller fixed prompt.**
   - ChatGPT: try a compact `baseInstructions` for a voice assistant in place of Codex's coding-agent instructions,
     and drop the plugin tools Zen never uses.
   - Claude: limit the thread to Zen's tools plus Chrome (FIX-PLAN item 7), and load skills on demand.
   - Measure the tokens (21–27K now) and the cold first word.
- **Done when:** a request after 10 quiet minutes starts its reply within 1 s of a warm one.

## R4 · Hear "done" sooner (½–1 day, then optional) — 0.8 s → ~0.35 s for finished sentences

1. **Punctuation decides.** The live words end with "?" or "." and read as complete: send after 0.35 s. They end
   mid-thought: 1.6 s, as now. Otherwise 0.8 s.
2. **Optional, behind a setting: start early.** At the first 0.3 s pause after a complete-looking sentence, start the
   turn. If more words come, steer them in (`turn/steer`) or interrupt and resend. This saves the pause on most
   turns, and costs some usage on false starts. Measure how often that happens before turning it on by default.

## R5 · First sound sooner (1 day) — 0.6 s → ~0.25 s

1. **Wake the audio output when the model starts writing** (`firstText`), and keep it up through the turn. Bluetooth
   outputs take a moment to wake.
2. **Hand out the first clause** (at a comma, after about 5 words) instead of the whole first sentence.
3. **Keep Zen's commonest short lines as ready-made audio:** "Done.", "On it.", "You're welcome.", and the quick-command
   confirmations.

## R6 · The quick lane, faster still (2–3 days, measure first)

1. **Measure a per-turn model switch** (`turn/start` `model: gpt-6-luna` for quick turns) against keeping one model.
   If switching loses the cache, it's slower, so keep one model.
2. **Small talk on the Mac.** Apple's on-device model (macOS 26, free, nothing leaves the Mac) answers "thanks", "how
   are you" and "what can you do" in about half a second. The engine is told, as with quick commands. It's text
   only; voice stays on Parakeet and Kokoro. Where it isn't available, the quick lane works as now.

## R7 · Bluetooth headsets without call-mode switches (1–2 days + hand tests)

- With a headset as the mic, the headset can switch between music and call mode up to twice a turn (~1–2 s and a
  glitch each time).
- **Lid open:** default to the Mac's own mic for listening. The headphones stay in music quality, and talking over Zen
  needs nothing more.
- **Lid closed:** hold the headset mic through the whole conversation (follow-ups included), not only one turn. Zen
  then sounds like a call for the whole conversation, but there are no switches.
- First do the round 1 hand tests that couldn't run: talking over Zen on the XM5 and the earbuds, and the 0.8 s pause.

## R8 · Feeling fast on long work (1 day)

- After 4 s, the current step is said once ("Searching your YouTube history"), then at most every 10 s. Tool events
  already carry the labels.

## R9 · Show when Zen is using the screen (1–2 days, design first)

A soft, blurred glow around the edges of the screen while Zen operates it, as other computer-use agents do. It says
"Zen has the mouse, hands off" without hiding anything. It's a glow, not a blur over the screen: you need to see what
Zen is doing.

- **Look:** a wide blurred band along the screen edge in Zen's own gradient (sky `#5CCCF9` → `#7FAEF8` → lilac
  `#C9A3F0` → pink `#FF72B8`), slowly turning around the edge and breathing. A thin sharp line sits inside it. A small
  pill under the notch reads "Zen is using your screen · Esc to stop". Design it in the Paper file first: a new frame on
  board 07, at rest and in motion.
- **When:**
  - fades in (0.3 s) at the first action that moves the mouse, types or takes a screenshot. Triggers: Zen's own control
    tools (`ComputerControl`, `onCapturing`), the brain's `screen` events, and ChatGPT's Computer Use plugin calls (seen
    as `mcpToolCall` items);
  - stays through a burst of actions;
  - fades out (0.5 s) 1.5 s after the last one, or at once on Stop / Esc.
- **Where:** on the display Zen is acting on (the screenshot tool knows which), and over full-screen apps and every
  Space.
- **Never in the way:**
  - a borderless, click-through window (`ignoresMouseEvents`), so the click self-test must still pass;
  - kept out of every screenshot: Zen's own captures already exclude Zen's windows, and `sharingType = .none` keeps
    it out of ChatGPT's plugin captures and `screencapture` too, so the AI never sees the glow;
  - Reduce Motion: a still glow; Reduce Transparency: a plain line.
- **Cheap to draw:** Core Animation only. A conic gradient layer turns through `transform.rotation` (GPU-composited),
  masked to the edge band, with the blur baked in once. No SwiftUI redraw per frame on a 5K display.
- **Tests:** the rule for when it shows (bursts, the grace period, Stop) as unit tests; the click test with the glow
  up; a check that a screenshot taken during an action has no glow in it.

## Order

| # | Step | Size | Why first |
|---|---|---|---|
| 1 | R1 bench + per-step timing | ½ day | every later step needs a before/after |
| 2 | R2.1 point ChatGPT at the fast tools | hours | likely halves computer-use time on its own |
| 2b | R9 the glow while Zen uses the screen | 1–2 days | independent of the rest; can go in alongside |
| 3 | R4.1 punctuation decides | ½ day | ~0.4 s off most hands-free turns |
| 4 | R5 first sound sooner | 1 day | ~0.35 s off every spoken reply |
| 5 | R3 never start cold | 2–3 days | 3–8 s off the first request after a pause |
| 6 | R2.2–2.5 element tools, screenshots, direct tools | 1–2 weeks | computer use on both engines |
| 7 | R6 quick lane, small talk on the Mac | 2–3 days | chat in ~0.5 s |
| 8 | R7 headsets, R8 spoken progress | 2–3 days | comfort and perceived speed |

## Decisions needed

1. **Start early (R4.2):** spend a little ChatGPT usage on false starts to save the pause on most turns?
2. **Warm the cache (R3.1):** one tiny throwaway request when you start talking after a quiet spell?
3. **Small talk on Apple's on-device model (R6.2):** it's on the Mac and free, but not open source (voice stays
   open source)?
4. **Headsets (R7):** with the lid open, listen with the Mac's mic by default?
5. **Models (R2.5, R6.1):** let Zen use another ChatGPT model for computer-use or quick turns when it measures faster?
