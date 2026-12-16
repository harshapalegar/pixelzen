# PixelZen fix plan (2026-11-26)

How bugs are found, what was fixed this round, and what's left in priority order. Every UI fix comes with a
check that clicks it for real (`Scripts/click-test.sh`) or a unit test (`./test.sh`).

## How we find bugs

- **Click self-test** (`Scripts/click-test.sh [filter]`, dev hooks on): 14 cases, each clicked with real mouse events
  through the window server. Covers every card type, the expanded island, the working pill, the bubble and
  card beside the desktop Zen, clicking Zen, its right-click bar. Run before every release, hands off the
  mouse (moving it shows "MOUSE MOVED (run again)").
- **Mic check** (`Scripts/mic-test.sh [default|builtin|<device UID>]`, dev hooks on): the running app opens the mic
  the way listening does while `say` speaks a sentence; the log shows the format, how much audio arrived, its level
  and what Parakeet heard. Uses the app's own mic permission. Core Audio's side: `log show --predicate
  'processImagePath CONTAINS "PixelZen"'` (look for `Format mismatch`, `Failed to create tap`).
- **Unit tests** (`./test.sh`): 206 Swift + 6 brain tests, lint. `release.sh` refuses to ship if they fail.
- **Log** (`~/.pixelzen/zen.log`): state changes, pet show/hide reasons, update steps, errors.
- **Crash reports** (`~/Library/Logs/DiagnosticReports/PixelZen-*.ips`).
- **Hand tests** (TESTING.md) for what the self-test can't reach: a real notch, voice, engines.

## Fixed this round

| Bug | Cause | Fix | Check |
|---|---|---|---|
| Clicks on notch cards did nothing (mic warning, Allow, chips) | The card's measured frame was wiped to zero by the Spacer below it, so the panel let every click through | Preference reducers keep the set frame | click test, `BarFrameTests` |
| A mic warning could turn into "Getting my better ears" and lose its buttons | Download progress rewrote whichever card was up | Moments carry a key; updates only reach their own card | click test |
| Clicking a single-action card's text did nothing | Only the button took clicks | The whole card does its one action | click test |
| Crash when an accessibility tool (VoiceOver, Raycast, window managers) read the menu bar | AppKit opened Zen's menu off the main thread | Menu delegates ignore off-main calls | crash reproduced, gone |
| The expanded island ignored actions set after it first opened | It copied the actions once | It calls the current ones | click test |
| Desktop Zen vanished over full-screen apps (Chrome, video) | It hid whenever a window covered a display, and stayed out of full-screen spaces | Stays (bottom of the screen); "Hide over full-screen apps" setting, off | hand test |
| Desktop Zen flickered through Chrome / computer-use tasks | Hidden for every screenshot | Screenshots leave out Zen's own windows | hand test |
| Card beside the desktop Zen offered "Pop out" | No floating case | Shows "Notch" (back home) there | click test |
| Engine names truncated ("CLAU…", "CHAT…") | Header ran out of room | Names never shrink; the subtitle gives way | hand test |
| Updates could never install | Required a Developer ID team that no build had | Same-signer rule (designated requirement); Gatekeeper still required when notarized | end-to-end local update, impostor refused |
| "Update ready" was only shown on a manual check | Never announced | Announced once when Zen is quiet, with the notes | local update |
| The island could snap shut right after opening | The app you were in took focus back as Zen activated, which looked like a click outside | Losing focus in the first second isn't a fold; it takes the keyboard back | click test (4 clean passes) |
| Release feed said macOS 13; the app needs 14 | Stale value | 14.0 | dry run |
| A license that ran out offline asked for the key again once back online | Launch decided before the check-in | Launch checks in first and renews | `anExpiredTokenRenewsAtLaunch…` |
| Losing the license while setup was pending skipped the Terms and setup | The lost-license path replaced launch's own next step | Activation resumes launch where it stopped | hand test |
| DMG said "FREE FOR MAC" | Pre-pricing wording | "MADE FOR MAC" | DMG |
| Zen froze at launch after an update, behind a Keychain password prompt | The license lived in the login Keychain; with the local (non-Developer ID) certificate every build is a new app to macOS, and the read ran on the main thread | License in `~/.pixelzen/license.json` (0600); the old Keychain copy moves over once, off the main thread | `theLicenseFileKeeps…`, relaunch without a prompt |
| Mic restarted 2–3× per turn, clipping words | Ducking creates a private output device; macOS announces it as a configuration change and Zen reopened the mic | Reopen only when the engine stopped or the input device/format changed | `AudioCaptureRestartTests` |
| A quick "yes"/"no" failed to transcribe | Parakeet refuses clips under 300 ms | Short clips padded with silence | `ParakeetPaddingTests` |
| "Getting my better ears · 99%" stuck at launch | Parakeet loaded outside the model tracker, which saw progress but never "ready" | The tracker follows the engines' own ready state | hand test |
| Bluetooth headphones' mic never used ("not detecting my headphones") | macOS sometimes connects headphones for sound only (no `:input` device); with the lid closed the built-in mic is off too, so Zen heard 2.5 s of silence and blamed the MacBook mic | Checked before listening: says the headphones have no mic yet and **Reconnect** brings it up (verified on a WH-1000XM5); with the lid closed, a real mic is used instead of the muted built-in one, never a loopback | `MicrophoneCheckTests`, live listen on the XM5 |
| (1.0.7, replaced in 1.0.9) Sony WH-1000XM5 mic sent only silence ("it thinks I'm not talking") | The headset's mic only works in a call: Zen opened it as a plain recording, built its ducking device on the headset as the call link came up (the mic restarted 2×), and judged "silence" 1.6 s in | Bluetooth mics open with voice processing (a voice call, as FaceTime/Zoom do); no ducking device on headphones in call mode; silence judged from the latest mic start, with 5 s for Bluetooth | live: XM5 heard a full sentence |
| "I can't hear anything: MacBook Air Microphone is sending silence" with a working mic (1.0.8) | AVAudioEngine binds the default input *and output* first (at the speakers' 96 kHz), then Zen switched it to the 48 kHz mic; the engine kept 96 kHz, Core Audio refused the tap (`Format mismatch … Failed to create tap`, 26× in one evening) and no audio ever arrived, which the silence check blamed on the mic | Capture rewritten on a plain HAL input unit (`MicInputUnit`): the mic is chosen before it starts, the output is never involved, the format is the mic's own; 16 kHz conversion on Zen's side (`PCMResampler`) | `theClientRateIsAlwaysTheMicsOwn`, `everyMicRateBecomesSixteenKilohertz`, `Scripts/mic-test.sh` |
| "Your microphone keeps switching" on the built-in mic: up to 13 restarts in one listen | Each format mismatch stopped the engine; Zen rebuilt it and hit the same mismatch | Changes are followed in place: a new rate reformats the same unit, another mic reopens, endless flapping (over 8 in 10 s) stops with a card | `aNewRateOnTheSameMicReformatsIt`, `aFewSwitchesAreFineButEndlessFlappingIsNot` |
| WH-1000XM5 silent after a restart (1.0.7–1.0.8) | Voice-call mode put the headset in call mode, which itself restarted the engine; tearing down the old engine put the headset back in music mode (`BluetoothFormatAutomatic`) 10 ms after the new one asked for call mode | No voice processing: the headset's `:input` opens like any mic (macOS switches it to headset mode) and its rate change reformats the same unit, so nothing undoes the switch | live XM5 check |
| The talk key froze Zen for 1–3.5 s with Bluetooth; a quick press caught nothing | The mic opened on the main thread | It opens on its own queue; audio is kept from the first callback | — |
| A hands-free listen that heard you could still give up after 20 s, if Apple's live preview stopped (Speech Recognition off, a recognizer error) | With Parakeet, "are you talking?" came only from the preview's words, and its errors were swallowed | Once the preview stops, the mic level decides instead; why it stopped is logged ("apple speech: …"), and so is giving up ("listening: no speech in 20 s (signal …)") | `Scripts/mic-test.sh` logs "preview heard" |
| "Sending silence" for a mic that sent nothing; a quiet room could look dead | Silence was a level threshold (-75 dBFS) that also counted "no audio at all" | No audio → reopen once, then "… isn't sending audio"; exact zeros → "sending silence"; anything else is a working mic | `nothingArrivedIsNotSilence`, `exactZerosAreDigitalSilence`, `aQuietRoomIsAWorkingMic` |
| Lid closed, WH-1000XM5 connected with its mic up, yet "OnePlus Buds 3 aren't connected · Connect" | The MacBook mic was chosen in Settings, and a chosen mic always won, even switched off by the closed lid; with it "unable to hear", the check offered other paired headphones | One rule for the mic Zen listens with (`MicrophoneCheck.listeningMic`), used by the check and by capture: the built-in mic of a closed MacBook gives way to a real mic elsewhere, chosen or not | `aChosenBuiltInMicGivesWayToConnectedHeadphonesWhileTheLidIsClosed`, `aChosenBuiltInMicIsSkippedWhileTheLidIsClosed`; live on the XM5 |
| Reconnect left the XM5 disconnected | Zen dropped the link and called the headphones back once; they missed the call (page timeout) and nothing called again | Waits for the drop to finish, calls with a 10 s page timeout up to three times; if they still don't come back, "… didn't connect" with Try again (no advice to disconnect what's already gone) | live: XM5 missed the first call, the second brought the mic up; dev hook `connectHeadset` |
| Headphones off or connected to the phone, lid closed: only "No microphone" | Paired headsets weren't considered | "… aren't connected" with **Connect** (most recently used paired headset with a mic) | `pairedHeadphonesThatArentConnected…` |
| A muted mic or input volume at 0 read as a broken mic | Silence wasn't explained | "… is turned down" with Sound Settings | hand test |
| Zen could stay "speaking" forever when the output changed mid-reply (headphones unplugged or switched to call mode) | The engine stops on a real output change; unplayed buffers never report back | Restart on the new output; a watchdog ends an utterance that can't finish | hand test |
| Two copies of PixelZen ran at once (DMG + Applications, double launch): every request answered twice | No single-instance guard | The newer build wins; a duplicate quits (and logs why) | `open -n` live test |
| The app could crash when the brain died a moment before a request | Old `FileHandle.write` raises on a closed pipe; SIGPIPE not ignored | SIGPIPE ignored; throwing writes | — |
| Logging could crash the app on a full disk; the log grew forever | Old `FileHandle.write`; no rotation | Throwing writes, flush before exit, rotation at 5 MB | — |
| The brain gave up silently after 5 crashes | Last word was "Restarting it" | Says it paused, retries on the next request, backs off between restarts | — |
| Unhandled promise rejections killed the brain mid-conversation | Bun exits on them | Logged, brain keeps running | — |
| Voice models on a full disk: "Getting my better ears · 0%" forever | No space check, failures untracked | Checked first; "Needs 0.9 GB free; this Mac has 0.3 GB" in the card and Settings | `aFullDiskIsNamed…` |
| `claude`/`codex` installed via nvm, npm-global, Volta, asdf, mise, pnpm or fnm looked "not installed" | Apps opened from the Dock get a bare PATH | Those folders (newest Node first) plus the login shell's PATH, read once in the background | `toolsInstalledThroughNodeVersionManagers…` |
| Sleep while listening woke up "listening" to a dead mic | No sleep/wake handling | Listening and speech stop before sleep; health checks re-run after waking | hand test |
| Backup device id in the Keychain (same freeze as the license) | Keychain | `~/.pixelzen/device.json`, old id carried over | — |
| `release.sh` died halfway on a full disk | No space check | Refuses to start under ~4 GB free | — |
| Icon buttons unnamed for VoiceOver (send, back, chips, dismiss) | No labels | Labels | — |

## Left to do, in order

### P0 — before selling

1. **Hand test on a notched MacBook.** No notch on the displays used here (LG UltraWide, BenQ). Check:
   - clicking the pill in the real notch;
   - hovering to peek;
   - no text behind the camera at default, Larger Text and More Space scaling.
   TESTING.md §4.
2. **Apple Developer ID and notarization.** Without them every new user gets a Gatekeeper warning on first
   open. Then `./release.sh` without `--beta`. Users on beta builds need one manual reinstall after the switch.
3. **Update infrastructure** (docs/zen/UPDATES.md):
   - `dl.pixelzen.app` (R2) doesn't resolve;
   - pixelzen.app still serves the old window-manager site, so there's no `latest.json` yet;
   - decide what old window-manager users get (its `appcast.xml`) before replacing the site.
4. **Payments.** Pricing and licensing are built (Solo $29, Household $49, Team $25/seat; keys from Dodo checkout,
   Ed25519 tokens, 60 days offline), but checkout and webhooks are off on pixelzen.app, so nobody can buy a key
   yet. Any build with licensing locks out a Mac without a key: connect Dodo before testers update to one, or
   send them keys.

### P1 — quality

5. ~~Mic restarts 2–3× per turn~~ (fixed in 1.0.4).
6. ~~Follow-up listening after every reply~~ (fixed 2026-11-28, docs/zen/EXIT-PLAN.md): Zen listens only after a
   reply that asks something; Settings → General → Follow-up listening picks When Zen asks / After every reply /
   Never.
7. **The brain inherits personal Claude Code MCP servers** (lean-ctx, pencil, Claude Docs…). A failing one
   (pencil) slows startup and adds noise. Consider limiting Zen to its own tools plus Chrome, or ignoring
   failures quietly.
8. **VoiceOver.** The island's chips report the whole pill as their frame, and buttons lack labels in
   places. Add accessibility labels and frames (`.accessibilityElement`, `.accessibilityLabel`).
9. **Old window-manager leftovers:** `Scripts/finalize-launch.sh`, `launch-readiness.sh`, `smoke-site.sh`,
   `generate-appcast.sh`, `configure-sparkle-key.sh`, `site/appcast.xml`. Remove once (3) is decided.

### P2 — later

10. **Intel Macs.** Universal builds compile, but nothing has been run on a real Intel Mac.
11. **App size.** The universal app is 189 MB (Apple silicon only: 92 MB), mostly the brain and models.
    Look at trimming the brain.
12. **Run the click test in CI**, or at least before every `release.sh`. It needs a logged-in GUI session.

## How a fix ships

Fix → `./test.sh` → click test on the new build → `./release.sh <version> <build> "notes"` (add `--critical`
for a fix that shouldn't wait). Every user has it within 6 hours, installed while Zen is quiet.
