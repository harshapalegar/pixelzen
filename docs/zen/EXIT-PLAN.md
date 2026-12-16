# Ending a conversation: plan (2026-11-28)

Zen doesn't let a conversation end. "Thank you" gets a "You're welcome" from the AI, then the mic opens again;
a finished task ends on a question that asks for another turn. From `~/.pixelzen/zen.log`, 2026-11-25 to 28.

## Status (2026-11-28)

Phases 1–3 are built, plus the hesitation-only part of phase 4, in the 1.0.9 (130) dev build:
`src/swift/app/conversation-end.swift` (`Closer`, `FollowUp`), the controller wiring, `FollowUpMode` in Settings, and
`VOICE_TURNS_PROMPT`. Tests: `tests/swift/conversation-end-tests.swift` (every closer from the log above, requests
that must stay requests, the follow-up rule, the config move), `speed.test.ts`. Live: `Scripts/exit-test.sh` passes
13 of 13 in the running app. Zen decides on a closer in about 1 ms, where the AI took 2 to 79 s. "How are you?" now
gets "I'm doing well, thanks." rather than "…How are you?", and the mic opens only after "What's your favorite
color?".

**Changed in 1.0.11:** follow-up listening is after every reply again (Settings: After every reply, the default;
When Zen asks; Never). Listening only after a question, with the AI told not to ask needless ones, meant Zen almost
never listened: you had to press the key for every follow-up. The exits stay: "thanks", "that's all", "you can go"
and "bye" end the conversation with no window, and "…, that's all" skips it. 1.0.10's stored `afterQuestions`
becomes `always`; the question-only mode is now `whenAsked`.

Where the build differs from the plan below:

- "Thanks", "that's all" and goodbyes get a word or two ("Anytime.", "Okay.", "Good night."). Being sent away ("you
  can go", "take a rest") or told off ("shut up and leave") gets no reply. Praise ("great job") gets "Glad it helped.",
  and a bare "okay" or "got it" just closes the island.
- "Okay", "perfect", "no" and "I'm good" on their own end the conversation only after a reply that wasn't a question
  (and only with no request running). For 2 minutes after a question, they're an answer and go to the AI.
- The plain stop words ("stop", "shut up", "be quiet") still stop everything, tasks included, as before. They're
  checked before closers.
- Only hesitation ("uh", "hmm") counts as nothing said. Background speech in a follow-up window is still answered;
  that's the rest of phase 4.
- Saying "thanks", "bye" or "leave" over Zen while it talks (with headphones) stops it; it doesn't resume.

## What the log shows

| # | Problem | Evidence |
|---|---------|----------|
| 1 | **Every spoken reply opens the mic again.** Nine call sites in `controller.swift` pass `config.isFollowUpEnabled ? .followUp : nil`, and none of them looks at what was said. | 105 follow-up windows for 112 replies. "Thanks" → "You're welcome" → listening again: 12 times out of 12 |
| 2 | **Each "thanks" costs an AI turn.** Zen answers small talk on the Mac only with Apple's on-device model. That model isn't available on this Mac, so every thanks or bye goes to ChatGPT. | 0 `small talk:` lines. Getting "You're welcome" took 2 to 5 s, and once 79 s (28 Nov 11:26, engine busy) |
| 3 | **Zen doesn't understand being dismissed.** "Okay, thank you, you can go", "Thank you, Zen. You can take rest", "Nothing else now" and "Shut the f*** up and leave" all went to the AI. Each got "You're welcome" or "Done." and opened the mic again. Only an exact "stop", "shut up" or "be quiet" ends things. | 26–28 Nov, 6 cases |
| 4 | **Zen asks questions it doesn't need.** ZEN_PROMPT bans closing offers but not closing questions. If you set your own Instructions, ZEN_PROMPT isn't sent at all. | 20 of 112 replies end in "?": "I opened Netflix. What would you like to watch?", "Doing well. How are you?", "…what can I help you with?" |
| 5 | **An open mic hears the room.** A follow-up window picked up background talk. Zen answered it with a question, which opened another window. | 28 Nov 11:16: "I am hurting uh la you are getting yeah yeah yeah" |

Getting from "thank you" back to rest takes 8 to 90 s today: the AI turn, the reply, then a 6 s window that listens to nothing.

## How it should behave

- A conversation ends in one of three ways: you say you're done, Zen gives its outcome without asking anything, or a
  follow-up window hears nothing.
- Zen listens hands-free only after a reply that asks you something. Otherwise it replies and goes to rest. ⌘J always
  starts a new turn.
- Saying thanks, that you're done, or bye never reaches the AI. Zen handles it on the Mac, at once, and doesn't listen
  afterwards.

## Phases

### 1. Closers end the conversation, on the Mac

- `Intent.closer(text:) -> Closer?` sorts what you said into three kinds. It matches only when the whole utterance is a
  closer, at most 10 words after normalizing. So "Thanks, now open Safari" and "No, I want you to open…" stay requests.
  - **thanks**: thanks, thank you (so much / a lot), cheers, appreciate it, thank you for asking; and the same after
    "(oh) that's great / perfect / incredible", "sure", "okay", "cool".
  - **done**: that's all / that's it (for now), nothing else (now), I'm good, all good; no / nope / no thanks / not now;
    on their own, okay / got it / cool / great / perfect / alright.
  - **dismiss**: you can go / leave / rest / take (a) rest (now), go to sleep, bye, goodbye, good night, see you, talk
    later, I'll call you if I need anything, leave, go away, shut (the f***) up and leave.
- `handleUtterance` checks for a closer right after spoken confirmations, before `QuickCommand` and `SmallTalk`, and
  calls `endConversation(closer:)`. That:
  - starts no AI turn and opens no follow-up window.
  - For thanks and done: says a short, fixed acknowledgement, rotating through "Anytime.", "You got it.", "Happy to
    help." and "Okay.", "Sounds good.". It's spoken with `then: nil`.
  - For dismiss: says nothing. It shows a short notice ("Here when you need me") and Zen goes to rest.
  - Leaves tasks running. Only stop or cancel stops them. While one is running, the reply says so: "Anytime. I'll tell
    you when <task> is done."
  - Sends `brain.note` with "[The user ended the conversation ("…"); Zen said "…".]", so the next turn knows, like small
    talk does.
  - Logs `closer [thanks]: "Thank you." → "Anytime."`.
- `handleCutIn`: if you say a closer while Zen is talking, it stops and ends there. It doesn't resume and doesn't add an
  acknowledgement.
- `SmallTalk` drops its closer patterns and keeps greetings, "how are you" and "what can you do".
- Tests: every closer from the log above should match. Requests that start with a closer should not.

### 2. Listen again only when Zen asked something

- One rule, applied when speech finishes, replaces the nine `config.isFollowUpEnabled ? .followUp : nil` sites:
  `FollowUp.shouldListen(after: spokenText, origin:, mode:)`. It has to wait for the end of speech because replies
  stream: the last sentence isn't known when speaking starts.
  - If the last sentence ends in "?", Zen listens for `followUpSeconds` (6 s).
  - Otherwise it doesn't listen. That covers closers, small talk, quick commands, errors, "On it" hand-offs, and a
    resumed reply that ends on a statement.
  - While Zen speaks, `speaking(then: .followUp)` now means "may listen afterwards". It still keeps a headset mic open so
    you can talk over Zen. The completion handler applies the rule.
- Settings → General → Follow-up listening becomes a picker: **When Zen asks something** (the new default), After every
  reply, or Never.
  - Config: `followUp: FollowUpMode` (`afterQuestions | always | never`).
  - `isFollowUpEnabled` stays so existing config files still load. A stored `false` becomes `never`.
  - Everyone else moves to `afterQuestions`. That move is the fix.
- Logs `follow-up: open (question)` or `follow-up: skipped (statement)`.
- Tests: a table of cases for the rule. Config: a missing setting becomes `afterQuestions`; `isFollowUpEnabled: false`
  becomes `never`.

### 3. The AI stops asking for another turn

- A new `VOICE_TURNS_PROMPT`, sent to both engines. It goes after your own Instructions, like SAFETY_PROMPT, so custom
  Instructions can't remove it:
  - End on the outcome. Ask a question only when you can't go on without the answer (a missing detail, or a choice
    that matters). Then ask exactly one, as the last sentence.
  - Never end with "anything else?", "what would you like to…?", "how can I help?", or "how are you?" asked back.
  - Zen listens for an answer only after a question, so a question means "I'm waiting for you."
  - When the user thanks you, says they're done, or tells you to go, answer in two or three words, with no question.
- The "no closing offers" line moves from ZEN_PROMPT into this prompt, so the rule lives in one place.
- The prompt for a task's final message (`tasks.ts`) gets the same rule: no question unless the task is stuck.
- Test: both engines' instructions include the prompt, with and without custom Instructions.

### 4. Follow-up windows answer only you (later, after measuring)

- In a follow-up window, drop utterances that are only filler ("yeah yeah", "uh", "hmm") or mostly garbled words
  instead of sending them.
- The harder question, whether speech is meant for Zen at all, waits until phases 1–3 are measured. With windows only
  after questions, far fewer will open.

## Decisions to confirm

1. **Default follow-up**: listen only after questions (recommended), or a short 3 s window after every reply.
2. **Answer to "thank you"**: a short spoken "Anytime." (recommended), or silent with just a chime and the island.

## How we'll know

From `zen.log` after a few days of normal use:

| | Now (25–28 Nov) | Target |
|---|---|---|
| Follow-up windows per spoken reply | 0.94 | ≤ 0.25 |
| Replies ending in "?" | 18% | ≤ 5% |
| AI turns spent on thanks or bye | 12 | 0 |
| From "thank you" to Zen at rest | 8–90 s | < 2 s |

Live checks, to add to TESTING.md:

- "Open Netflix" → "Netflix is open." No follow-up window.
- "Thank you" → "Anytime." The mic is off and the island closed within 2 s, with no `turn N` line.
- A request where Zen has to ask something ("Which day?") → it listens, and the answer goes through.
- "Okay, thank you, you can go" while a task runs → Zen goes quiet and rests. The task finishes and is announced.
- "Thanks, now open Safari" → Safari opens.
- Talk over a reply with "thanks" → Zen stops and doesn't resume.

## Files

- `src/swift/app/controller.swift`: `handleUtterance`, `handleCutIn`, the completion in `speak(feed:)`, the nine
  follow-up call sites, `Intent.closer`
- `src/swift/app/small-talk.swift`: closer patterns removed
- `src/swift/core/config.swift`, `config-migration.swift`, `src/swift/settings/panes.swift`: `FollowUpMode`
- `src/typescript/constants.ts`, `session.ts`, `codex.ts`, `tasks.ts`: `VOICE_TURNS_PROMPT`
- `tests/swift/intent-tests.swift`, `speed-tests.swift`, `config-tests.swift`, `src/typescript/speed.test.ts`
- `docs/zen/TESTING.md`: the live checks
