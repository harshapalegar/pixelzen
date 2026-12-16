# Other apps' sound while Zen talks (2026-12-01)

The complaint: "when Zen is talking and listening, the music behind isn't properly and smoothly turned down, and when
the response is done it takes a long while for the output to be right again." The user plays music in YouTube
(Chrome) with the WH-1000XM5 as mic and output, lid closed. Settings → Other apps: Lower (to 15 %).

## What was wrong

| # | Bug | Evidence and cause |
|---|-----|--------------------|
| D1 | **Other audio was never turned down at all, since 1.0.10.** | The last "ducking: other audio lowered" was 29 Nov 11:30:50; 30 s later Zen updated to 1.0.10, the first build signed with Developer ID. macOS ties System Audio Recording to the signature, so the grant was gone, and Zen never asked again: every turn since logged "skipped, System Audio Recording isn't granted". |
| D2 | **With headphones as the mic, never turned down during a conversation.** | Since 1.0.7 lowering is skipped while the headphones' own mic is open ("skipped, the headphones are in headset mode"): building the tap mid-switch once silenced the mic, and "macOS lowers other audio for the call itself". That was true of the voice-processing mic; since 1.0.9 the mic is a plain HAL unit, so nothing lowered anything. Since 1.0.15 the headset's mic stays open for the whole conversation, so this was every turn. |
| D3 | **Music stuck in call quality for 20 s after "thanks".** | After a closer ("Okay, thank you", "that's great") Zen kept the headset's mic open for the rest of its 20 s hold: its "You're welcome" is spoken without the speaking state, which is what ends the hold. The headphones stayed in call mode (mono, muffled) until then. Seen 4 times on 1 Dec evening. |
| D4 | **Music pumped up and back down while Zen worked.** | The 3 s hold after you stop talking ran out while ChatGPT wrote the answer (2–15 s), so the music came back up, then went down again for the reply. |
| D5 | **A tap built for one output kept running on another.** | Only a change of default output device was followed. Headphones switching in or out of headset mode keep their device and change its rate. |

## What changed

1. **Asking for the permission.** The first time lowering is wanted and System Audio Recording isn't granted, Zen
   asks (macOS shows its prompt; it was "not asked yet" for the new signature). Denied: a notice with Open Settings,
   once a launch. The log says which.
2. **Lowering in headset mode.** Once the headphones' mic has sent sound for 0.4 s (the call link is up), the tap is
   built, never mid-switch. Measured on the XM5: other audio is down 1.0–1.1 s after the mic opens, and the mic
   stays live with the tap running.
3. **Following the output.** The default output's sample rate is watched too: a tap built for the old format goes;
   still wanted, it's built again on the new one (after the headphones settle); not wanted, the audio is simply back.
   An output that keeps changing (5 times in 10 s) is left alone.
4. **The mic goes when you're done.** After a closer, the headset's mic is let go as soon as Zen's word ("You're
   welcome") ends, so the headphones are back in music mode at once.
5. **No pumping.** Other audio stays down while Zen works on what you just said, for up to 15 s
   (`duckWhileWorkingSeconds`); a reply that isn't coming (the work ends without one, or you said you're done) lets it
   up at once. With nothing coming, it comes back 0.8 s after Zen stops (was 3 s).
6. **Smoother.** Down in 0.3 s (was 0.12), back up in 1.2 s (was 1.0). Each restore logs how long it was down and how
   loud the lowered audio was ("restored (after 15.4 s, loudest -18 dB)"); "nothing playing" means the tap heard
   nothing.
7. Taps are taken down off the main thread: stopping a device on headphones that are switching modes can wait.

## Tested (WH-1000XM5, lid closed, a music track playing underneath)

`Scripts/duck-test.sh <music file>`, two conversations:

| Ending | Lowered after the mic opened | Down until the answer | Mic let go after the end | Music back after the end |
|---|---|---|---|---|
| The follow-up window runs out | 1.1 s | yes, 15.4 s, no pumping | at once | 2.1 s |
| "Thanks, that's all." | 1.0 s | yes, 13.2 s | 1.8 s (after "Happy to help.") | 4.0 s |

The tap heard the music at -18 dB each time, and the mic was live in the follow-up window. `Scripts/route-test.sh`
with the music playing: replies said to the end (13.1 s, 10.0 s), lowered for each whole conversation. In one run
ChatGPT took 77 s to answer, its reply came just as the mic was let go, and both fixes worked together: the speaker
played the sentence again, and other audio was lowered again on the new output within 0.2 s.

Before this, the same session in 1.0.15 logged only "skipped" lines: nothing was ever lowered.
