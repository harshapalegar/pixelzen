# Hearing the Mac's own sound

Status: built 2 Dec 2026, released in 1.0.17 (build 138) on 4 Dec 2026. Taking it out as you speak (below): built 4
Dec 2026, released in 1.0.18 (build 139) on 4 Dec 2026.

## The problem

Zen took sound the Mac itself was playing for something you said, and answered it.

- 30 Nov 13:24: "Make it full screen." The film's next two lines of dialogue went to the AI along with it.
- 2 Dec 09:29: in a follow-up, a song on YouTube came through the speakers. Zen heard "Okay, thank you. He came saved
  from the hermit crab behavior." and answered.
- While Zen talks, the same thing set off talk-over ("barge-in") when music, not you, was playing.

Echo cancellation only removes Zen's own voice. Other apps' sound reaches the mic untouched.

## The idea

The ducker already taps every other app's audio to lower it while Zen listens (`audio-ducker.swift`, DUCKING.md). The
tap now also keeps the last 30 s of that sound (`PlayedAudio`, a real-time-safe ring timed by host clock). When a listen
ends, what the mic heard is held against what the Mac played over the same seconds (`ComputerSound.check`):

1. **Sound.** Compare the 20 ms log-energy envelopes of the mic and the played sound. Use 0.6 s windows with a 0.1 s hop,
   and allow 0–0.5 s of lag, which covers the speakers, the room and buffering. A frame counts as the Mac's only if every
   window covering it correlates at r ≥ 0.6. The utterance is **only the Mac** when all three of these hold:
   - at least 0.3 s is loud;
   - less than 0.4 s of it isn't explained by the Mac's sound;
   - the overall correlation is ≥ 0.5.

   In that case nothing was said, and the listen ends quietly. This test doesn't need Parakeet, so it also runs while
   Parakeet is still loading.
2. **Words.** Otherwise, Parakeet transcribes what the Mac played. Each sentence of the transcript that is ≥ 60 % the
   Mac's words (LCS match, `BargeIn.matchedWords`) is removed. Sentences of one or two words ("Stop", "Moving,
   shaking") are removed only when a longer sentence was the Mac's too, because short words come up in any song. While
   Zen talks, short clips (`stripsShort`) remove them too.

Where it runs:

- **The end of a listen** (`withoutTheMac`): only what you said goes on, or nothing.
- **Early start at a pause** (`readPause`): the same check runs before a sentence is sent early.
- **Talk-over** (`checkCutIn`, `checkShortSound`): a cut-in whose words were all the Mac's counts as echo. Zen carries
  on.

## Taking it out as you speak (1.0.18)

The check above only drops what the Mac said. When you talk over a video, Parakeet still hears both, and wrote down
the video's words instead of yours (4 Dec: "I am playing a video on YouTube and press the option, then it starts
listening to the video rather than me"). Hands-free was worse: the video's talk never paused, so the listen ran 30 s.

So the mic now goes through an echo canceller on its way in (`LiveEcho`, `src/swift/audio/echo-canceller.swift`).
LocalVQE v1.3 is a small neural model (4.8M parameters, Apache-2.0, run by FluidAudio on the CPU, 2–3 ms per 16 ms
hop). It takes what the tap recorded out of what the mic heard and leaves your voice. It runs only while Zen
listens, only with the System Audio Recording permission, and only once something plays. Everything stays on the
Mac. The model (about 20 MB) is downloaded once.

The start of a listen needs care. The tap's first frames come 0.1–0.3 s after the mic's, and the model needs a moment
to line the two up. In live checks, a word of the video slipped through there, read as "Yeah.", and a hands-free
listen ended before you had said anything. So:

- **The mic waits for the tap,** up to 0.8 s (it's up in 0.1–0.3 s). With something playing, what came before it
  comes out silent, since there's nothing to take the Mac's sound out by. With nothing playing, it goes on as it was.
- **The first half second runs through the model twice:** once to line up, then again from the start, so it comes out
  clean too.
- **The tap records only while something plays.** A tap up for 0.25 s with nothing recorded means the Mac is quiet:
  the mic goes on as it is, and the model starts when a sound does. Once started, it runs to the end of the listen,
  through pauses, which also takes out the room's echo of the last sound.
- **A faint hiss (-66 dBFS) under what comes out.** Where only the Mac's sound was, the model leaves near-perfect
  silence, and Parakeet then dropped the words of a whole read.
- **A new tap is a new signal** (the output changed, or another listen): the model starts over.

Measured live on 4 Dec: MacBook Air, its own mic and speakers, the Mac at 31 % unless noted. A video or music played
with afplay, and Zen played a spoken request itself, so the request isn't in what the tap records, as with a real
voice. The score is word errors against what was said (0 = every word right).

| Case | Echo cancelling off | On |
|---|---|---|
| Quiet room, hold the key / hands-free | 0 / 0 | 0 / 0 |
| Talking video, hold the key | 0 | 0 |
| Talking video, hands-free | 4.56 (the video for 30 s) | 0 |
| Talking video, other audio left as it is, hold the key | 0.44 (the video's words added) | 0 |
| Soft voice over a talking video, hold the key | 1.00 (none of your words) | 0.31 (a name misheard) |
| Mac at 60 %: talking video, hands-free | | 0 |
| Music, hands-free; at 60 % | | 0.15 ("Priyasin"); 0 |
| Talk over music at 50 %, both modes | | 0 |

Hands-free listens over a video ended 1.1–1.4 s after you stopped, as in a quiet room, except for requests ending
"…is?", which waited 2.8–3.0 s. The fix (`EndOfSpeech` trusts a question mark on stranded words) isn't measured live
yet: `Scripts/echo-test.sh` checks it.

## The tap in each "other audio" setting

| Setting | Before | Now |
|---|---|---|
| Lower / mute | tap lowers other apps | same tap, also records |
| Pause media | paused, no tap | paused, plus a "follow" tap for anything that keeps playing |
| Leave as it is | no tap | "follow" tap: records and replays at full level |

On macOS 26.3, an `.unmuted` process tap reads silence (-59 dB). A `.mutedWhenTapped` tap records properly (-30 dB). So
the follow tap mutes the source and plays it back at gain 1, which sounds the same to you. A follow tap is dropped as
soon as the listen ends. A lowering tap fades back up, as before. Every tap needs the System Audio Recording permission;
without it, nothing changes.

## Testing

`Scripts/hear-test.sh [--manual] "<what the Mac plays>" ["<what you say>"]` runs in the running app (it needs
`ZenDevHooks`). afplay really plays the Mac's sentence, quietly, so the real tap records it. Meanwhile a listen hears a
file in place of the mic: the Mac's sentence a third as loud and 0.1 s later, plus your sentence if one is given. Nothing
goes to the AI; the result is the `hear test: heard …` log line. It works with the lid closed.

Results on 2 Dec (Lower, MacBook speakers path through the tap):

| Case | Result |
|---|---|
| Only the Mac playing | dropped (follows 0.92, 280 ms later) |
| You talking over the Mac | your words kept exactly |
| "Make it full screen." then film dialogue | film sentences removed |
| "Okay, thank you." then lyrics | lyrics removed |
| A short lyric alone | dropped by the sound check |

Unit tests: `tests/swift/computer-sound-tests.swift` (strip cases, synthetic speech-like envelopes, `PlayedAudio`
read-back by time, the whole check) and `aWordCutShortAtTheClipsEdgeIsZens` in `speed-tests.swift`.

## Not yet proven

- A real room: every test fed the mic from a file. Real speakers and a real mic add reverb and the Mac's own volume
  curve. The thresholds above have margin, but check `heard [mode]: only the Mac's sound…` lines in zen.log after a day
  of use.
- Talk-over changes have only been tested by unit tests, not live.
- Headphones: the mic can't hear the Mac's sound, so nothing should ever be removed. The sound check requires the mic to
  follow the played sound, and the words check only removes sentences that match.
