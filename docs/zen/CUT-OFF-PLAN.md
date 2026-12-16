# Cut off mid-sentence: bugs and plan (2026-12-01)

The complaint: "when I'm talking in a follow-up, it doesn't let me finish the sentence, and it jumps to the follow-up at
once." `~/.pixelzen/zen.log` (26 Nov to 1 Dec) shows two separate problems that both feel like this:

- **A. Zen stops listening while you're still talking.** In a hands-free turn (a follow-up window, after "Hey Zen",
  after you talk over Zen, or a tap of the key), a pause to think ends the turn and the half-sentence goes to the AI.
- **B. Zen stops its own reply and starts listening.** With the lid closed and the WH-1000XM5 as the mic, Zen hears
  its own voice in the headset's mic, treats it as you talking over it, and stops after a second or two.

## Round 2: Zen stopped by itself in 1.0.14 (2026-12-01, evening)

"It just shuts itself and starts listening, without anyone interrupting." In 1.0.14 the echo check worked (twice
"barge-in: heard Zen's own voice; carrying on"), then turned listening while speaking off for 10 minutes, as
designed. From then on, every reply stopped 2–3 s in and Zen went straight to the follow-up:

    16:42:15.878 state: idle -> speaking … audio: mic released
    16:42:18.359 tts: 2 part(s), 12.2 s of audio, 2 heard to the end, over 2.5 s
    16:42:18.360 follow-up: listening

| # | Bug | Cause |
|---|-----|-------|
| C1 | **A reply ends 2–3 s in, and Zen listens.** | With the lid closed, the headset's mic is held from your request into the reply only while Zen listens for you talking over it. Once that was off, the mic was let go as Zen began to speak. The headset left call mode a second later, macOS changed the output under the speaker and dropped the audio waiting to play, and its buffers reported as played. The speaker counted the whole reply as heard. |
| C2 | **A changed output loses the rest of the reply.** | The speaker's restart after `AVAudioEngineConfigurationChange` only restarted the engine: the dropped audio was gone, and a reply either "finished" at once or sat silent until the watchdog (seen 27 Nov). Any change does this: headphones in or out, another app opening the headset's mic. |
| C3 | **The watchdog can cut a slowly written reply short.** | It allowed the reply's seconds of audio from its first sound, gaps included, so a reply written with pauses between sentences could be stopped before its last sentence ended. |
| C4 | **"Okay" or "mm-hmm" over Zen stops it.** | Any word that wasn't Zen's or a filler counted as you cutting in, even one: a backchannel, or one word from someone nearby. |
| C5 | **After you cut in, your first words go alone.** | "Check you." went to the AI 0.85 s after you stopped (you meant "check my emails"), as the usual 0.8 s pause applied right after Zen fell silent. |

Fixes:

1. A Bluetooth headset's mic open as Zen starts to speak stays open until it's done, listening for you or not, and is
   held from your request to the reply whether or not Interrupt by voice is on (lid open with a chosen headset mic
   too). The headset stays in one mode for the whole conversation and is let go when Zen rests.
2. The speaker keeps each part's audio until it has played. Audio reported as played well before it could have been
   (0.5 s early) was dropped; that, or a change notice with the engine stopped, plays the reply again on the new
   output from the start of the part that was playing (up to 6 times a reply; a missing output is retried for 3 s).
3. The watchdog waits for when the audio will have played (`playsUntil`), not for the reply's length from its start, and
   plays the reply again once before giving up.
4. A lone word that isn't Zen's, or only "okay", "yeah", "mm-hmm" and the like, is `.brief`: Zen carries on, and it
   doesn't count toward turning listening while speaking off. Stop words still stop it; talking on is read again in
   1.5 s. The words a cut-in heard are now logged.
5. After you cut in, a pause shorter than 1.5 s (`cutInPauseSeconds`) doesn't end what you're saying.

Tested on the user's Mac (lid closed, OnePlus Buds 3 as mic and output):

- `PixelZen --route-test` (Zen's speaker and Kokoro, the real headset): before the fix, letting go of the mic as the
  reply starts gave "12.2 s of audio, 2 heard to the end, over 3.1 s" with 1.5 s of sound, as in the log. After
  it: `hold` 12.6 s, `release` 15.5 s ("playing again from part 1"), `release@6` 19.2 s (from part 2), `flap` (let go,
  opened again 4 s in) 16.6 s, each heard to the end. A 6 s silence once seen right after another run let go of
  the mic (the headset still switching) didn't come back in four more runs.
- `Scripts/route-test.sh` in the app (real listen on the headset's mic, the request handed in as heard, the AI's real
  reply): 4 of 4 turns, Interrupt by voice on and off, said to the end (9.2–13.2 s), first sound 0.16–0.21 s after the
  first sentence, the mic let go only after the follow-up window. The same script against a build with the old mic
  rule fails: the mic let go before the reply, first sound 7.9 s late, and the output changing mid-reply (saved only
  by fix 2).
- The same on the WH-1000XM5 (lid closed): `--route-test` `release` 15.3 s, `release@6` 19.2 s, `flap` 16.9 s, each
  heard to the end; `hold` 12.6 s (one 7.5 s silence on the very first run after the headset connected, when its call
  mode is first set up; not seen again). `Scripts/route-test.sh`: 6 of 6 turns said to the end. The first turn
  replayed 1.0.14's sequence: the mic heard Zen twice ("The moon…"), Zen carried on both times, listening while
  speaking went off for 10 minutes, and every reply after kept the mic and played to the end.
- An engine torn down while the XM5 changes mode held the main thread in `AudioOutputUnitStop` for a long while
  (the route test's own teardown, now fixed by keeping its speaker). The app keeps one speaker for its whole life.
- 333 Swift tests (`.brief` cases, `strippingEcho` keeping your "yes", `Speaker.isDropped`).

## Status (2026-12-01)

Everything in the plan below is built and unit-tested (329 Swift tests). It isn't committed and hasn't been tried live
in the app yet.

- The pause rule, replayed on the 207 hands-free utterances in the log since 27 Nov: 188 (91 %) keep the 0.8 s pause,
  7 wait 1.8 s and 12 wait 2.4 s. Most of those 19 were the cut-off ones, or "Hmm.".
- The echo check, with real models: Kokoro said Zen's 1 Dec reply, the audio was band-limited, turned down 18 dB and
  given room noise, then cut to the first 1–1.5 s. Parakeet heard "Your main ultimate.", "Your main ultraweight.",
  "Your main ultra lights.", "Your main ultra wide screen.", "On your second screen.", and "Code is making your
  pixels.". All read as Zen's own voice. Your words over that echo ("Make it shorter please, and tell me only
  about the side.") read as you. The cut-off last word comes out garbled, so one unmatched word at each end of the
  clip doesn't count, and two words that make one of Zen's ("ultra wide") count as that word.
- `PixelZen --transcribe` hangs after Parakeet loads. To try clips, use FluidAudio's own CLI
  (`.deps/FluidAudio`: `swift build -c release --product fluidaudiocli`, then
  `fluidaudiocli transcribe clip.wav --model-version v3`). It needs the network for its model check, and it stalls
  after about 10 runs in a row.

## The bugs

| # | Bug | Evidence |
|---|-----|----------|
| A1 | **A pause to think ends your turn.** The pause that ends a hands-free turn is 0.8 s (Normal). It's 1.6 s only when Apple's live preview ends on a word like "and" or "um". That preview lags behind and adds a full stop at any pause, so most hesitations get just 0.8 s. | Follow-ups sent half-said: "Can you open uh YouTube and play me uh the music I was playing prior to uh this" (27 Nov, pause 0.84), "Can you open Netflix and start um", "…where I left it from", "Uh can you uh clear my Netflix stats and can" (30 Nov, 1.67). Every cut-off one lacks the closing punctuation Parakeet puts on a finished sentence. |
| A2 | **An early start sends half a sentence to the AI.** The early start (sent at a 0.35 s pause) checks only Apple's preview for a full stop, not Parakeet's own words. The AI starts working, and can start acting, on half a request. | 30 Nov 21:55:58: "Uh can you uh clear my Netflix stats?" went out early. You were still talking, so it was dropped 0.4 s later. |
| A3 | **A turn that can't end.** A hands-free turn ends only once Apple's preview shows words. When the preview shows none, the turn hangs until something else ends it. | 1 Dec 10:03:19 → 10:03:48: a 29 s listen, "pause 23.66". |
| B1 | **Zen hears itself and stops talking.** While Zen speaks, Silero listens on the headset's mic, and half a second of "speech" stops Zen. Silero can't tell your voice from Zen's own voice leaking into the mic, and nothing checks the words. | 1 Dec 10:03–10:04: 3 cut-ins in 45 s, each 1–3 s after Zen's first sound. The first "request" Parakeet heard began with Zen's own words: "Your main culture" (Zen: "Your main ultrawide…"). You then said "I didn't hear you. Can you continue?" and "Continue, continue." |
| B2 | **A false cut-in loses the reply.** When nothing follows a cut-in, Zen waits the 20 s ⌘J timeout, then goes to rest. The rest of the reply is gone. It only carries on if a transcript comes back empty. | 1 Dec 10:04:02 → 10:04:22: "no speech in 20 s", and the reply was never finished. |
| B3 | **Zen's echo becomes part of your request.** A cut-in keeps 1 s of audio from before it, and that audio holds Zen's voice too. | "Your main culture. I didn't hear you. Can you continue?" was sent to the AI as your words. |
| B4 | **Zen thinks you heard the sentence it was cut off in.** A part counts as heard as soon as it starts playing. Cut off 1 s into a 6 s sentence, Zen tells the AI you heard it, and "go on" skips it. | 1 Dec: "sent with what you'd heard (91 of 249 characters)". You'd heard 3 words, and the answer went on from the second screen, skipping the first. |
| B5 | **"Continue, continue" goes to the AI.** Only one exact "continue" or "go on" carries on, on the Mac. Doubled words and "I didn't hear you" go to the AI, which takes 1–2 s and writes a new answer. | "Continue, continue." and "I didn't hear you. Can you continue?" both went to the AI on 1 Dec. |

Seen in the same log, not part of this fix:

- The first word came 8.3 s late on 1 Dec turn 3 ("voice 8.33"). The video project was rendering voice lines with
  `PixelZen --say` at the time (15 Kokoro loads at 09:59). That's load from outside Zen, not a Zen bug.
- In a follow-up window a TV or a nearby voice keeps the turn open and gets added to your request ("Make it full
  screen. I don't know, it just seems kinda weird…", 30 Nov). That's EXIT-PLAN phase 4, background speech.

## Plan

### A. Let you finish

1. **Parakeet reads each pause.** In a hands-free turn, once you've been quiet 0.35 s, Parakeet transcribes what
   you've said so far. That's the same pass the early start already made. Its words decide how long to wait:
   - It ends in ". ? !" and doesn't trail off: send after the chosen pause (0.8 s on Normal).
   - It has no closing punctuation, so you stopped mid-sentence: wait **1.8 s**.
   - It ends on "and", "um", "the", a comma, or (unpunctuated) "can", "would", "I", "what"…: wait **2.4 s** (was 1.6).
   - If the read is late (a busy Neural Engine), wait up to 0.6 s more for it, then fall back to the preview words.
   - Apple's preview alone (Parakeet still loading) keeps today's rule, with the longer mid-thought wait.
2. **The early start needs Parakeet's words to be a finished sentence**, not just the preview's. It reuses the pause's
   read, so it no longer transcribes twice.
3. **Silero's speech counts even when the preview shows no words.** The pause read then decides whether you said
   anything. No words means it was noise, and the no-speech timeout applies as before.

### B. Let Zen finish

4. **Check the words before stopping Zen.** When Silero hears half a second of speech over Zen, Zen's voice dips as it
   does today, and Parakeet reads the last 1–3 s of the mic. It's compared with what Zen has just said, as words in
   order, allowing a letter or two of difference:
   - Mostly Zen's own words (60 % or more), or no words: Zen comes back to full volume and carries on.
   - Anything else, or a stop word Zen didn't say ("stop", "wait"): Zen stops and listens, as today.
   - Two false cut-ins in a row within a minute (echo or empty): Zen stops listening while it speaks for 10 minutes
     (the existing switch), and logs it.
   - Without Parakeet (still loading): as today.
5. **Nothing said after a cut-in: Zen carries on in 3 s**, from the sentence it was cut off in, not after 20 s with
   the reply lost.
6. **Zen's own words come off the front of what you said** after a cut-in: leading sentences that match what it was
   saying ("Your main culture.") are dropped. If nothing is left, it carries on.
7. **The sentence that was cut counts as unheard** unless 80 % of it had played. Replies are tracked per chunk (the
   chunks Kokoro already speaks), so "go on" and the AI's "what you'd heard" start from the sentence you missed.
8. **More ways to say "go on" and "say that again" are handled on the Mac:** doubled words ("continue, continue"),
   "can you continue", "I didn't hear you (, can you continue)", "what?", "sorry?".

### Tests

- `EndOfSpeech`: a table of cases from the log. Finished sentences wait the base pause, unpunctuated ones 1.8 s,
  trailing ones 2.4 s. The early start needs a finished sentence.
- `BargeIn.verdict`: Zen's own words (exact, garbled, cut short) read as echo. Your words, a stop word, and a reply
  that reuses some of Zen's words ("no, the second screen") read as you. Nothing heard reads as nothing.
- `BargeIn.strippingEcho`: "Your main culture. I didn't hear you." → "I didn't hear you."
- `Speaker.Progress`: the playing chunk counts as heard only once it's mostly played.
- Intents: the new "go on" and "say that again" phrases, and requests that must stay requests.

### Live checks (TESTING.md)

- Lid closed, WH-1000XM5: ask for a long answer and don't talk. Zen finishes it. The log has no "barge-in: you
  talked over Zen", or at most "barge-in: Zen's own voice" lines.
- Same setup, say "wait" or "make it shorter" over the reply: Zen stops within about 0.7 s.
- In a follow-up, say "Can you open YouTube and play… uh… the music from yesterday", pausing 1.5 s at "play" and at
  "uh": it goes as one request.
- "What time is it?" in a follow-up is still sent after about 0.8 s.

## Files

- `src/swift/audio/voice-activity.swift`: `EndOfSpeech` (punctuation-aware pauses), `BargeIn.verdict` and
  `strippingEcho`
- `src/swift/app/controller.swift`: pause reads, end of turn, early start, checking a cut-in, carrying on after an
  empty one, `Intent` phrases
- `src/swift/text-to-speech/speaker.swift`: per-chunk progress, `saidSoFar`
- `src/swift/app/constants.swift`: the new waits
- `tests/swift/speed-tests.swift`
