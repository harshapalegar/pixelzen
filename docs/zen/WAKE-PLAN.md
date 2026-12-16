# "Hey Zen": plan (2026-11-29)

Say "Hey Zen" and Zen wakes up, with no key. "Hey Zen, open Netflix" works in one breath. Everything runs on the
Mac with the models Zen already ships: Silero for voice detection, Parakeet for the words. Nothing is recorded or
sent anywhere.

## Status: built in 1.0.12 (v1)

The decisions were taken as recommended: the phrase is "Hey Zen", it's off until you say yes to a one-time card, and
it pauses (saying why) when the only mic is Bluetooth headphones.

- Code: `src/swift/app/wake-word.swift` (the phrase, when to check, which mic, when it listens, other apps
  recording, lock and sleep) and the "Hey Zen" section of `controller.swift`. Tests:
  `tests/swift/wake-word-tests.swift`, live: `Scripts/wake-test.sh`.
- Measured on a MacBook Air, lid open, `say` through the speakers: 11/11 live cases pass, repeatedly; reading the
  phrase takes 80–135 ms; a request is answered about 0.9 s after you stop talking (time and date, no AI); soft
  speech (speakers at 30%) still wakes it.
- CPU while waiting in a quiet room: about +1.2% of one core over Zen at rest without it (5.4% vs 4.2%). Without
  the quiet gate below it was +2.1%.

Different from the plan:

- **No separate `WakeListener`.** The controller's one `AudioCapture` stays open while it's wanted, and its ring
  buffer (now 6 s) gives a wake its audio from the start of what was said.
- **Parakeet mishears the name.** Live checks heard a clear "Hey Zen" as "Hey Zan" and "Hey San". After a calling
  greeting (hey, hi, hello) those count too; after "okay" only "Zen" does ("okay, so…" is said all the time). "Hey
  Jen", "Hey Sam" and "hey then" never wake it. A listen begun by the phrase takes it off more leniently (one letter
  off), and one waiting for the request after "Hey Zen" and a pause takes off only the phrase said again.
- **Accents.** With an Indian English accent (a person, and the Rishi voice), Parakeet writes "Hey Zen" said alone
  as "It's in.", "He's in.", "As in" or "Hey, then.". Said alone (the whole of what was heard, one to three words,
  read once it's over), these wake it too: `WakePhrase.isSaidAlone` takes a front vowel, s or z, a front vowel and an
  n ("It's on." and "Hey son" don't count), or "hey" with a cut-short name ("Hey Z.", "Hey, Sand."), but not names
  that sound the same (Hasan, Zain, Sean). Never at the start of a longer sentence: "He's in the kitchen" doesn't
  wake it. Checked against 84 things said by people talking near the Mac (an hour of a household): no false wakes.
- **Read twice when short.** Talk nearby can run on past the phrase, so it's first read while still going on, and
  that read can cut it short ("Hey Z."). Anything with up to 3 s of speech is read again when it ends.
- **A quiet gate.** While Zen only waits for "Hey Zen", a 256 ms chunk quieter than about -52 dBFS reads as silence
  without running Silero (a quiet room measured -58 dB, speech nearby about -30, people talking across a room -40 to
  -52). The first three quiet chunks in a row still go to Silero, so a soft syllable mid-word doesn't reset it.
- **Debugging a miss:** `defaults write com.pixelzen.app ZenWakeDebug -bool true` and relaunch: the log gets each
  sound (speech probability and level per chunk) and what Parakeet read. It puts what's said nearby in the log, so
  turn it off after (`defaults delete com.pixelzen.app ZenWakeDebug`) and remove the `wake debug:` lines.
- **Apple's live preview keeps audio sent before it's ready.** It used to drop it, so a listen that began with the
  phrase's pre-roll heard nothing and timed out.
- **Pauses:** no display-asleep or Low Power pause (the lock covers the first; the gate keeps the cost down). No
  separate "Pause Hey Zen for an hour": the menu's "Pause Zen" pauses it too. "Pause during calls" (on by default)
  can be turned off.
- **The phrase alone** listens for the request for the follow-up time; if nothing comes, `wake: dismissed (nothing
  followed)`. A listen that heard only the phrase (said slowly) listens on for the request instead of giving up.
- **Never logged:** what's said nearby (unless `ZenWakeDebug` is on). Only `wake: N things said nearby, none to Zen`
  every 25.
- Settings lives in Voice (not General): Wake word, "“Zen, …” works too", "Pause during calls", "Use headphones'
  mic".

## Soft calls (1.0.18, 4 Dec 2026)

"I have to raise my voice and call it four times." Measured live: four voices (Rishi, Aman and Tara, Indian English;
Samantha), each calling three ways ("Hey Zen." alone, said quickly, and "Hey Zen, what time is it?"), played through
the speakers at 12 % and 20 % (a quiet voice at a desk), with people talking in the room for part of it. Before the
changes below, 3 of 40 soft calls woke Zen.

- **Parakeet read the room.** A check reads from a moment before Silero heard speech to half a second after it
  stopped. For a soft call that's mostly the room's quiet, and Parakeet made words of it: "He's in the middle of the
  year.", "Please end.". Now each check is first cut to the sound (`WakeAudio.trimmed`). It works in 20 ms frames:
  the room's level is the 10th percentile, sound is anything 12 dB above that, and 0.2 s is kept before the sound and
  0.3 s after it. At 9 dB, talk across the room counted as sound.
- **More ways of writing it said alone:** "It is in.", "He is in.", "P is in.", "Please in.", "Please end.", and
  after a greeting "Hey Zim" and "Hey Z".
- **A short sound holds a word or two.** When the sound lasted 0.75 s or less, only the first two or three words
  count. A half-second "Hey Zen" was read as "He's in the middle of the".
- **A cut read must hold up.** Cutting can take the soft end off a word. Across the room, "Has anything else?" lost
  its end, read as "Hazen.", and woke Zen. So a cut read that isn't "Hey Zen" itself (a greeting, then the name) is
  read again, all of it. It wakes Zen only if that read is the phrase too or, once the sound has ended, nothing at all
  (a soft call lost in the room's quiet). This second read happens only when the first would wake Zen.

Results: soft calls went from 3/40 to 34/40, and normal calls were 19/20. In 56 phrases that must not wake Zen, there was one false wake before the re-read (the "Hazen." above) and
none after it. `Scripts/wake-test.sh --soft` runs the live checks quietly.

## Talk going on (1.0.18, 4 Dec 2026)

A check read only the first 1.25 s of what was said, and its end if it lasted 3 s or less. So "Hey Zen" said
straight after other talk, with no pause ("Okay, I'll check that later. Hey Zen, what time is it?"), was never read:
Silero hears one long sound, and the phrase isn't at its start. The same goes for a call over a video or people
talking.

- **Reads while talk goes on.** After the first check, the last 2 s are read again every second (`WakeSpotter`
  `.roll`), and the last 2.5 s once a long sound ends. These reads take "Hey Zen" only where it starts a sentence
  (`WakePhrase.within`): first, or after a full stop, question mark or exclamation mark. After a comma it counts too,
  but only with a pause after the name ("…went really well today, hey Zen."), so "so, hey Zen is a word" doesn't.
  The forms said alone ("He's in.", "It's in.") never count here: "He's in." is said all the time.
- **The end of a short sound** (3 s or less) also takes the phrase where it starts a later sentence, with the same
  whole-read check as a cut read.
- **Where the listen starts.** Found while talk goes on, the listen starts just before the phrase (word times from
  Parakeet), so a request in the same breath is all kept, and `WakePhrase.strip(afterTalk:)` takes off the end of the
  word before it ("Later, hey Zen, what time is it?"). Found at the end, the request read with it goes at once.

Results, played through the speakers (four voices, "Hey Zen" straight after a sentence): 0 could wake before; 7/16
with the reads while talk goes on; 21/32 and 20/32 with the comma and end-of-sound rules. The misses are Parakeet's
spellings that can't be trusted inside talk ("Hey then", "He's in", "A Zen", "Hey Sam"). Replaying all 2,212 reads
that didn't wake Zen on 4 Dec (room talk, 754 reads of a playing video, the 56 phrases) through the new rules woke on
7, all of them test calls.

**Over a video it's still a miss.** With a news video playing from the Mac's speakers, 0 of 40 calls woke Zen before
(33 never read) and 0 of 40 after (all read, but Parakeet wrote "Yeah." or "Well," for "Hey Zen"). Offline, with the
calls mixed into a recording of the video at known levels: read as a sound of their own, 11/20 woke Zen at +12 dB
over the video and 2/20 at +6 dB. The echo canceller (LocalVQE) takes the video out but mangles the short call: 7/20
at +12 dB. So echo cancelling at rest wouldn't fix it.

**A keyword spotter doesn't fix it either (5 December).** FluidAudio's `CtcKeywordSpotter` scores "Hey Zen" against
what a second, smaller model (Parakeet CTC 110M, CC-BY-4.0, 106 MB) hears frame by frame, instead of reading a
transcript. Tried offline (`PixelZen --spot`, local builds) on 264 clips made with `say`: 16 calls ("Hey Zen." and
"Hey Zen, what time is it?" in 8 voices), alone and mixed into a news recording at +12, +6 and 0 dB; 10 phrases that
mustn't wake Zen ("Hey then", "Hey, Sam", "Hazen", "Hey, man", "He's in", "The zen of it", "Hey Siri", "Hey Ben",
"Okay then", "Hi there") in 4 voices at the same levels; and 40 stretches of the news alone. These are digital mixes,
with no speakers or room, which would only make it harder.

- The small model hardly hears the name. What it writes for the calls said alone is "Heen", "H in", "Hy then",
  "C on" or nothing, though "what time is it" comes through.
- So its scores don't tell a call from other speech. Calls said alone scored -7.6 to -2.3 (the average
  log-probability per token; 0 is certain). "Hey, Sam", "Hey, man" and "Hey Siri" scored up to -4.2. Over the news,
  no call scored above -5.5, below the phrases that mustn't wake.
- No threshold helps. At -4.0 it caught 6 of the 16 calls said alone and none over the news. To catch any over the
  news, the threshold had to drop to -6.0, which caught 2/16 at +12 dB and 2/16 at +6 dB but also woke on 39 of the
  160 other phrases and 3 of the 40 news stretches.
- Parakeet with Zen's rules did better on the same clips: 10/16 alone, 5/16 at +12 dB, 2/16 at +6 dB and none at
  0 dB. It woke on 6 of the 160 phrases ("He's in" said alone, 4 times; "Hey then", twice) and on none of the news.
- Neither spelling nor hardware changed this. FluidAudio lowercases the phrase while this model writes "Hey Zen" with
  capitals, so the capitalized spelling was tried too, and so was the CPU instead of the GPU. The spotter costs about
  15 ms per second of audio.

Not adopted. What could work is a small model trained on "Hey Zen" itself, with media mixed into its training: a
project of its own. Until then, hold the talk key over a video. That listen takes the Mac's sound out, and Settings
says so.

## How it should behave

- **Waking.** "Hey Zen" (also "Hi Zen", "Okay Zen") at the start of what you say → a soft chime, and the island
  opens listening, as if you had held the talk key.
  - The words after it are the request. "Hey Zen, what time is it?" goes as soon as you stop talking.
  - "Hey Zen" on its own listens for the request (`followUpSeconds`, 6 s). If nothing comes, the island closes
    quietly with no AI turn, and the log records it as a possible false wake.
- **After waking, nothing changes.** Follow-ups, "thanks"/"that's all" and barge-in work as they do now
  (EXIT-PLAN.md).
- **Not mid-sentence.** "I love Zen gardens", "then send it", "hey Jen" never wake it. The phrase has to start what
  you say, or a sentence in it ("Talk going on" below).
- **Never from its own voice.** While Zen speaks, the wake word is off; you can talk over Zen as today.
- **The talk key and ⌘J keep working**, and so does dictation.

## When it listens, and when it doesn't

The wake word needs the mic open all the time, so:

- **The orange mic dot stays on** in the menu bar while it's on. macOS shows it and nothing can hide it. Settings
  says so next to the switch.
- **Audio stays in memory.** It sits in a 6 s ring buffer that is overwritten as it goes, and is never saved. Only
  speech is checked, and only on this Mac.
- **Paused automatically** (the menu bar says why):
  - the screen is locked, the display is asleep, or the Mac is asleep;
  - another app is recording, such as a call in Zoom, Meet, FaceTime or Teams. macOS 14+ can tell which processes
    are using input (`kAudioHardwarePropertyProcessObjectList`, `kAudioProcessPropertyIsRunningInput`);
  - **the only mic is Bluetooth headphones.** Holding their mic open keeps them in call mode, so music and Zen's
    voice drop to phone-call quality for as long as the wake word is on. That's **your usual setup** (lid closed,
    WH-1000XM5 / OnePlus Buds). The wake word then needs a wired, USB or display mic, the Mac's own mic with the
    lid open, or the "Use my headphones' mic anyway" switch, which warns about the quality.
  - Optionally in Low Power Mode.
- **Menu bar:** "Pause Hey Zen for an hour".
- **Household plans:** every Mac in earshot with its screen on wakes. Each Mac answers only while its screen is on
  and unlocked; Macs can't agree on one between them without a network, which Zen doesn't use for this.

## Phases

### 0. A way to measure it
- `Scripts/wake-test.sh` plays phrases with `say` into the running app, with ducking off as in mic-test.sh, and
  counts the `wake:` lines in zen.log.
  - Positives: "Hey Zen", "Hi Zen, what time is it", the phrase at 1 m and at 3 m, and quiet.
  - Negatives: "then", "send it", "hey Jen", "Zen garden", "Ben", "Zen" said mid-sentence.
- A soak: an hour of podcast or TV audio from the speakers, counting false wakes.
- Log lines:
  - `wake: heard "hey zen…" (score, ms)`
  - `wake: dismissed (nothing followed)`
  - `wake: paused (reason)`
  - `wake: resumed`

### 1. A mic that stays open (`WakeListener`)
- One `AudioCapture` is kept open while the wake word is on and allowed. It's the same capture a turn uses, so a
  wake hands its audio straight to the turn: no reopen and no lost first words. With the pre-roll included,
  "Hey Zen open Safari" needs no pause.
- Silero runs on every 256 ms chunk, as it already does while listening. Nothing else runs in silence.
- Mic choice follows today's rules (`CapturePlan.target`), with one addition: never a Bluetooth headset mic unless
  you allowed it.
- The pause rules above are re-checked on lock/unlock, sleep/wake, audio device changes and recording processes
  coming and going.

### 2. Hearing "Hey Zen" (v1: Parakeet checks the start of each utterance)
- When Silero hears speech start, Zen waits for about 1.2 s of it, or its end if sooner. Parakeet then transcribes
  the first ~1.6 s, pre-roll included. That takes about 0.1 s on the Neural Engine, and the model is already loaded
  for listening.
- `WakePhrase.match(text) -> .wake(rest: String?) | nil` is a pure function with a test table, like `Closer`:
  - it accepts "hey/hi/okay zen" at the start, plus Parakeet's spellings of Zen ("zen", "zenn", "xen");
  - it gives back the rest as the request;
  - Strict (the default) needs "hey/hi/okay"; Relaxed also takes "Zen, <request>".
- On a match, the turn takes over the same audio, and Parakeet's normal transcript of the whole utterance (minus
  the phrase) is what's sent.
- Cost: one short Parakeet run per thing said near the Mac. Nothing at all in a quiet room.

### 3. Settings and the island
- Settings → General → **Wake word**: Off / "Hey Zen". Below it: Strict / Relaxed, "Use my headphones' mic anyway"
  (with the call-quality warning), and the orange-dot note.
- A one-time card after updating offers to turn it on. It's off until you say yes.
- The island shows nothing new while waiting. The menu bar icon gets a small dot while the wake word listens, and a
  line saying why when it's paused.

### 4. v2, after measuring v1: a tiny "Hey Zen" model in front
- If v1 costs too much in a busy room (Parakeet on every snippet of a meeting or a TV), or wakes too slowly, add a
  small always-running "Hey Zen" detector (openWakeWord or microWakeWord style, Core ML, a few hundred KB, about
  1% CPU). Parakeet then only confirms its hits.
- Positives can be generated on this Mac with Kokoro's voices. Negatives need licensed audio.
- **Licence check first.** openWakeWord's published models are CC BY-NC-SA, so they can't go in a paid app. Zen
  would train its own, on data whose licence allows commercial use. Porcupine isn't open source and needs a paid
  licence, so it's out under Zen's voice rules.

## Decisions to confirm

1. **The phrase:** "Hey Zen" (recommended: "Zen" alone is one syllable and collides with "then" and "send"), or
   "Zen" alone.
2. **Default:** off, offered once (recommended, because of the always-on orange dot), or on for everyone.
3. **Bluetooth-only Macs (your lid-closed setup):** pause the wake word (recommended) and say why, or keep the
   headset mic open with call-quality audio.

## How we'll know

| | Target (v1) |
|---|---|
| Clear "Hey Zen" at a desk wakes it | ≥ 95% |
| From the end of "Hey Zen" to the chime | ≤ 0.6 s |
| False wakes from TV, podcasts, meetings | ≤ 1 per 8 hours |
| False wakes from Zen's own voice | 0 |
| CPU while waiting, quiet room / people talking nearby | ≤ 1% / ≤ 5% of one core |

Live checks, for TESTING.md:

- "Hey Zen, open Notes" (one breath) → Notes opens.
- "Hey Zen" … pause … "what time is it" → it answers.
- "I like Zen gardens" → nothing.
- A call in another app → the menu bar says paused, and saying "Hey Zen" does nothing.
- Lid closed with only Bluetooth earbuds → paused, saying why.

## Files

- `src/swift/audio/wake-listener.swift` (new): the always-open capture, pre-roll, Silero gating, pause rules.
- `src/swift/app/wake-phrase.swift` (new): `WakePhrase` matching and splitting, pure and tested.
- `src/swift/app/controller.swift`: `wake(rest:)` starts a turn from the wake listener's audio, and hands the mic
  back when the turn ends.
- `src/swift/core/config.swift`: `wake: WakeSettings` (`isEnabled`, `strictness`, `allowsHeadsetMic`), off by
  default.
- `src/swift/settings/panes.swift`, the menu bar menu, the one-time card.
- `tests/swift/wake-phrase-tests.swift`, `Scripts/wake-test.sh`, `docs/zen/TESTING.md`.
