# PixelZen 1.0 — test checklist

Current build: the newest `build/PixelZen-<version>-<build>.dmg` (signed with the local development certificate,
**not notarized** until the Developer ID arrives). Mark each line ✅ / ❌ and note the Mac, macOS version and display.

Logs: `~/.pixelzen/zen.log`. Settings: `~/.pixelzen/config.json`. Conversations: `~/.pixelzen/threads/`.

Dev hooks (`defaults write com.pixelzen.app ZenDevHooks -bool true`, then relaunch) drive the `Scripts/*-test.sh`
harnesses. They exist only in local builds (`./build.sh` compiles them in with `ZEN_DEV_HOOKS`): `release.sh` leaves
them out, since any program on the Mac could post them, so a released or installed copy ignores the scripts.

## 0. Test matrix

Run sections 1–4 on at least:
- [ ] A notched MacBook (Air or Pro), built-in display, default scaling
- [ ] The same MacBook at "Larger Text" and "More Space" scaling (System Settings → Displays)
- [ ] An external display without a notch (lid open, then lid closed / clamshell)
- [ ] Two displays at once, with a full-screen app on one of them
- [ ] Claude engine (Claude Code signed in) and ChatGPT engine (Codex signed in)

## 1. Install and first run

- [ ] Open the DMG: sky background, "DRAG ZEN HOME", Zen icon left, Applications right, footer "V1.0 · MADE FOR MAC"
- [ ] Drag to Applications, open. On a new Mac Gatekeeper warns (expected until notarized): right-click → Open
- [ ] No license on this Mac: "Unlock Zen" opens before anything else; a key copied from the receipt is filled in;
      Activate → "Zen is yours" → setup. Closing the window unlicensed quits
- [ ] Key already used on every Mac of the plan: the other Macs are listed with "Move it to this Mac"
- [ ] First launch: Zen hops up from the Dock and zips into the notch; the first window (key, or setup) pours out of
      it (click skips; Reduce Motion just shows it)
- [ ] First screen: the stage loops (hold ⌥ → listening → On it → Done), the title types in, lines rise in turn
- [ ] Welcome: Let's go is disabled until the Terms box is ticked
- [ ] Engine: Claude / ChatGPT rows show the right state (installed, signed in, plan). Install and Sign in open Terminal
- [ ] Permissions: Microphone, Accessibility, Screen Recording turn to READY after granting; Automation says LATER
- [ ] fn key step is skipped automatically when the talk key is Option (default)
- [ ] Voice: Parakeet, Kokoro and Silero show progress then READY (after a download, GETTING READY while macOS gets
      it running, not a bar stuck at 99%); voice chips play a sample
- [ ] First task: holding ⌥ lights the keycap; Done shows "You're all set", confetti, and folds into the notch
- [ ] Quit and reopen: setup does not run again; permissions are not asked again; the key is not asked again
- [ ] After an update: no Keychain password prompt (a copy from 1.0.3 or earlier asks once, to move the license)
- [ ] Any launch with the voice models already downloaded, including the first after an update (Parakeet then takes up
      to a minute to get ready): no "Getting my better ears · 99%" card; zen.log has no `problem: speech-model` line
- [ ] Offline launch with a valid license works; a license past its 60 offline days renews by itself once back
      online (no key prompt)

## 2. Talking

- [ ] Hold ⌥ (either side), speak, let go: the island drops from the notch with a soft shadow and a breathing
      sky-to-pink glow, "LISTENING", waveform follows your voice
- [ ] The log shows no "device configuration changed" while other audio is lowered; a one-word "yes" is heard
- [ ] Let go → it sends at once; hint says "Release to send"
- [ ] ⌥ used in a shortcut (⌥⇧V, ⌥-click) does not start Zen
- [ ] Esc while listening cancels
- [ ] After a reply, follow-up listening starts ("Listening for a follow-up"; "Listening for your answer" after a
      question); say
      something, pause → it sends about 0.8 s after you stop ("Send after a pause", Settings → General: Quick /
      Normal / Relaxed); stop mid-sentence ("Can you open YouTube and play…") → it waits ~1.8 s; end on "and…",
      "um…" or "can…" → it waits ~2.4 s (docs/zen/CUT-OFF-PLAN.md); "Can you open YouTube and play… uh… the music
      from yesterday" with 1.5 s pauses goes as one request; stay silent → it closes after the follow-up time (it
      never closes early on a click or a cough)
- [ ] Ending a conversation (docs/zen/EXIT-PLAN.md): `Scripts/exit-test.sh` (or `--local`, no AI) passes. By voice:
      "open Notes" → it opens and listens for a follow-up (log: `follow-up: listening (…, always)`); "thank you" →
      "Anytime." at once, no `turn N` line, the island closes; "okay, thank you, you can go" or "shut up and leave"
      → Zen goes quiet; "thanks, you can go" while a task runs → "…I'll tell you when it's done", and the task still
      reports; "play some jazz, that's all" → no follow-up after the reply; say "thanks" over a long reply (with
      headphones) → it stops and doesn't resume. Settings → General → Follow-up listening: When Zen asks listens only
      after a question (log: `follow-up: skipped (no question, whenAsked)`); Never turns it off
- [ ] A reply starts speaking while it's still being written (log: "reply (spoken as it streamed)")
- [ ] Every spoken request logs one "turn N [engine · mode]: …" line; `Scripts/latency-report.sh` summarizes them
- [ ] "What time is it?", "volume up", "set the volume to 30", "pause", "next song", "turn on dark mode",
      "open Notes", "open YouTube", "how much battery": answered at once with no "ChatGPT via Codex"/Claude turn
      in the log ("quick: …"); "play the F1 song" and "open my last PDF" still go to the engine
- [ ] Talk over Zen (Settings → Interrupt by voice): lid open with headphones (the Mac's mic listens), or lid
      closed with a Bluetooth headset (its mic stays open through the turn; Zen sounds like a call). Its voice
      dips at once and stops within ~0.7 s; say "make it shorter" → the new answer takes the change and doesn't
      repeat what you heard. "Stop" / "wait" stops it; "go on" (or "continue, continue", "I didn't hear you, can
      you continue?") carries on from the sentence it was cut off in; "say that again" repeats it. A cough
      or "mm-hmm" lets it carry on. On speakers it doesn't listen while speaking.
- [ ] Zen doesn't cut itself off (docs/zen/CUT-OFF-PLAN.md): lid closed, WH-1000XM5 as the mic, ask for a long
      answer and stay quiet. Zen finishes it. The log has no "barge-in: you talked over Zen", at most
      "barge-in: heard Zen's own voice (…); carrying on", and after two of those "barge-in: off for 10 min". Cut in
      and say nothing → it carries on within ~3 s ("barge-in: nothing said after cutting in; carrying on").
- [ ] Zen says every reply to the end with Bluetooth headphones as the mic, talking over it on or off
      (docs/zen/CUT-OFF-PLAN.md, round 2): `Scripts/route-test.sh` and `Scripts/route-test.sh --no-interrupt` (dev
      hooks on, lid closed, keep quiet) print "OK". The log has no "audio: mic released" before the follow-up window
      ends, and each "tts:" line has every part heard, over at least its seconds of audio.
- [ ] The speaker survives its output changing mid-reply: `.build/debug/PixelZen --route-test "<two sentences>" X`
      with headphones as the mic and output, X = `hold`, `release`, `release@6`, `flap`. Each takes at least the
      reply's length; with a change the log says "playing again from part N", and `ZEN_ROUTE_TRACE=1` shows the output
      rendering after it.
- [ ] Other apps go down while you talk and Zen answers, and come back right after (docs/zen/DUCKING.md):
      `Scripts/duck-test.sh <music file>` with Bluetooth headphones as the mic prints "OK" (lowered ~1 s after the mic
      opens, down until the answer, back within ~4 s of the end, the mic still live). Without System Audio Recording,
      Zen asks for it the first time (or shows Open Settings if it was denied).
- [ ] Zen hears you, not the video the Mac plays (docs/zen/HEARING-THE-MAC.md, "Taking it out as you speak"):
      `Scripts/echo-test.sh` passes (a local build, System Audio Recording on, lid open, the Mac's speakers at your
      usual volume, a quiet room). It holds the key and goes hands-free in a quiet room and over a talking video,
      speaks the moment a listen starts, and starts the video mid-sentence. The log has "echo: … with the Mac's sound
      taken out" for each listen with the video. Then do it yourself: play a YouTube video, hold ⌥ and ask something.
      Zen gets your words, not the video's.
- [ ] Say "okay" or "mm-hmm" while Zen talks (barge-in on): it carries on ("barge-in: heard a word, not a request").
      Talk over it and pause after a word or two: it waits ~1.5 s before sending, so the rest of what you say is kept.
- [ ] Holding ⌥ while Zen speaks also cuts it off, and the next answer knows what you'd heard
- [ ] Hands-free, say a full question ("What's the capital of Australia?") and stop: the log shows "early start: sent
      0.3x s after you stopped" and then "early start kept"; say "Find flights to Goa." then keep talking: "early start
      dropped", and only the full request is answered
- [ ] While Zen operates the screen (or ChatGPT's Computer Use does): a soft glow in Zen's colours turns round the
      edge of that display, "Zen is using your screen · Esc to stop" shows; Esc stops the work; the glow fades ~1.5 s
      after the last action; it never takes a click; a screenshot taken meanwhile has no glow in it
- [ ] "Use ui_elements on the front app": the log shows `steps: … (ui_elements)` with the tool well under a second
- [ ] Long work says one plain progress line after ~4 s ("Looking at your screen."), never a command line
- [ ] Apple Intelligence on: "how are you" is answered on the Mac ("small talk:" in the log)
- [ ] Lid open, Bluetooth headphones on, no mic chosen in Settings: the log says "capturing … from MacBook … Microphone"
      and the headphones stay in music quality
- [ ] After 5+ quiet minutes, press ⌥ and ask something: the log shows "warming the cache while you talk", and the
      reply's first word comes in ~2 s, not 5–10
- [ ] ChatGPT: a request right after launch starts at once (the log shows "app-server ready" at launch, and
      "ChatGPT via Codex" within ~0.1 s of "heard"); a big thread is compacted soon after launch, and a request
      during a compaction stops it rather than waiting
- [ ] Typed request in the expanded view (click the notch) works and Enter sends
- [ ] Silent mode: replies appear without being spoken

## 2b. "Hey Zen" (docs/zen/WAKE-PLAN.md)

- [ ] `Scripts/wake-test.sh` passes (lid open, sound on the speakers, Other apps "Nothing", wake word on, screen
      unlocked the whole time): seven phrases that must not wake it ("It's on.", "He's in the kitchen."…), one
      breath, said quickly, a short request, a pause then the request, the phrase alone (dismissed), "Zen, …" with
      "“Zen, …” works too" off, and the Rishi (Indian English) voice with a pause then the request
- [ ] `Scripts/wake-test.sh --soft` passes: the same phrases, said quietly as at a desk
- [ ] Straight after other talk, no pause: "Okay, I'll check that later. Hey Zen, what time is it?" → it answers the
      time (and only the time). "So, hey Zen is a funny name." → nothing
- [ ] Someone with an accent says "Hey Zen" a few times, alone and with a request. If it misses, turn on
      `ZenWakeDebug` (WAKE-PLAN.md) to see what Parakeet read, then turn it off and remove the `wake debug:` lines
- [ ] After an update, ~12 s after launch: the "New · “Hey Zen”" card, once. Not now → never again; Turn on →
      "Say “Hey Zen” any time". The orange mic dot stays on while it listens
- [ ] Settings → General → “Hey Zen”: Status says "Listening" (or why it's paused); the menu header says
      "Say “Hey Zen” or press ⌥" and a paused reason shows under "Listen for “Hey Zen”"
- [ ] Right after launch: "Paused: getting the speech models ready" until Parakeet is loaded (~25 s), then listening
- [ ] Lock the screen → `wake: paused: the screen is locked`; unlock → listening again
- [ ] A call in Zoom, Meet or FaceTime → `wake: paused: <app> is using the mic`; "Hey Zen" does nothing until it ends
- [ ] Lid closed with only Bluetooth headphones → "Paused: the only mic is your Bluetooth headphones" (they stay in
      full quality); "Use headphones' mic" → it listens through them
- [ ] Talking over a reply, ⌥, ⌘J and dictation work as before with it on; Zen's own voice never wakes it
- [ ] Quiet room: `top -pid $(pgrep -x PixelZen)` shows about 1% more than with it off

## 3. Microphone problems

- [ ] Mic permission off → "Zen needs microphone access" + Turn on (opens Privacy & Security → Microphone)
- [ ] Lid closed with no external mic → "No microphone" or "I can't hear anything: … is sending silence" + Choose mic
- [ ] Choose mic lists every input; picking one says "Listening with …" and is used next time
- [ ] Chosen mic unplugged → "Your chosen mic isn't connected", system mic used
- [ ] Lid closed, Bluetooth headphones with a mic: Zen listens with the headphones, not the (off) built-in mic
- [ ] Same, with the MacBook mic chosen in Settings: still the headphones, no card asking for other headphones
- [ ] Reconnect / Connect on a headset card: the log shows "mic is up" (after "didn't answer (try 1 of 3)" at worst)
      and Zen listens; it never leaves the headphones disconnected without a "… didn't connect · Try again" card
- [ ] Bluetooth headphones (AirPods, Sony, Bose): the log says "capturing … from <headphones>", then (as they switch
      to headset mode) "… changed to 16000 Hz x1; carrying on" and "ducking: skipped"; a sentence is heard in full
- [ ] `Scripts/mic-test.sh default` and `Scripts/mic-test.sh builtin` (lid open): "mictest: heard" is the sentence
      and "mictest: preview heard" has words (Apple's live preview, which tells Zen you're talking);
      also with the speakers at 96 kHz and the mic at 48 kHz (Audio MIDI Setup), the setup 1.0.8 heard nothing in
- [ ] No "Format mismatch" / "Failed to create tap" from PixelZen in `log show` after a listen
- [ ] Lid closed, headphones off / connected to the phone: "… aren't connected" → Connect → listens through them
- [ ] Input volume at 0 (Sound → Input): "… is turned down" with Sound Settings
- [ ] A dead mic (FOUNDATION-PLAN §9): `Scripts/dead-mic-test.sh` (a virtual input that sends only silence, Microsoft
      Teams Audio, BlackHole or Loopback, stands in, picked in Settings): a talk moves off it about 2.5 s in ("audio: …
      sent only silence; listening with … instead", the bar "Listening with …") and goes on; the next talk goes
      straight to the real mic; "Hey Zen" stays on the picked mic and pauses ("your chosen mic sends no sound"); picking
      a mic again forgets what was found. Your mic and "Hey Zen" settings come back at the end
- [ ] By hand, a USB mic with a mute switch, muted and picked: a talk says "… sends no sound, so I'm listening with
      MacBook … Microphone. Go ahead." and hears you; "Hey Zen" pauses instead of moving to the MacBook's mic
- [ ] By hand, a USB interface at 96, 176.4 and 192 kHz (Audio MIDI Setup): `Scripts/mic-test.sh <its UID>` hears the
      sentence, with the peak where it is at 48 kHz (the converter above 96 kHz lost 1.6 to 7 dB before 1.0.19)
- [ ] By hand, the system's default input set to a silent virtual device, Zen on "System default", "Hey Zen" on: the
      log shows "wake: … sends only silence" handled by moving to the MacBook's mic ("listening with … instead")
- [ ] Unplug / switch headphones while Zen speaks: the voice continues on the new output or stops; never stuck "speaking"
- [ ] Headphones connected for sound only (no mic in Sound → Input): "… has no mic yet" → Reconnect → "mic is on",
      then it listens. Bluetooth permission is asked for the first time here

## 4. The notch and the island

- [ ] Notched Mac: no text or button is ever behind the camera housing (listening, working, reply, Allow/Skip, errors, expanded view)
- [ ] Nothing is drawn at the top of the screen while idle (no fake notch on external displays)
- [ ] While Zen works in the background: the working pill shows the step and the moving dots; it's centred on the notch, sized to it, and disappears when the work ends
- [ ] Hover the notch (notched Mac): Zen peeks; click opens the expanded view; right-click opens the menu
- [ ] Expanded view: engine switch, task cards, conversation, composer; scrolls; Esc / click outside folds it
- [ ] Every button in the island responds on the first click (Copy, Stop, Allow, Skip, moments).
  Automated: `defaults write com.pixelzen.app ZenDevHooks -bool true`, relaunch, then `Scripts/click-test.sh`
  (clicks every card type with real mouse events; don't touch the mouse for ~40 s)
- [ ] A card with one action (mic access → Turn on) does it when you click anywhere on it
- [ ] Long replies scroll inside the island; a long request in "On it" wraps to two lines
- [ ] At rest on a notched Mac nothing shows beside the notch: all of Zen's black stays inside the notch's outline
  (`PixelZen --render-island`, then look at `resting-rest-notch.png`); on hover and while Zen works, the pill is
  still centred on the notch and sized to it
- [ ] Camera-island MacBook Pro (FOUNDATION-PLAN §12). Without one: `Scripts/island-test.sh` plays the 16-inch's
  island on this Mac (dev hook `cameraIsland`) and checks every frame of it, Apple's capsule beside the camera, the
  touch target, that a tap on the pill opens Zen and that a click on the camera stays Apple's (it moves the pointer
  for about 10 s, and stops if you use the Mac). On the hardware: the six steps under "On the hardware" in §12

## 5. Engines

- [ ] Claude: request runs, steps show, reply spoken
- [ ] ChatGPT: request runs through Codex, reply spoken
- [ ] "Ask ChatGPT to …" / "use Claude for …" switches engine and sends the rest
- [ ] Engine limit → "… LIMIT REACHED" with Use the other engine / Wait (never switches silently)
- [ ] Signed out → "… IS SIGNED OUT" with Sign in / Use the other engine
- [ ] Restart the app: the same conversation continues (both engines)
- [ ] Threads window lists Claude and ChatGPT conversations with steps and replies; Continue works

## 5b. Failures that explain themselves; Report a problem (FOUNDATION-PLAN §8)

- [ ] `Scripts/problems-test.sh` (dev hooks on; leave the mouse alone while its click test runs): every card
      (`forceProblem`) with each button pressed in rehearsal; engine errors down the real path (`engineResult`); the
      disk check; a screenshot without Screen Recording; the click test on every card's buttons; the report private.
      `--mail` also opens the report's Mail draft
- [ ] Menu → Report a Problem…: the window shows the whole report (versions, timings, recent errors, no words of
      yours); ticking "Add what you said…" adds them, ticking the screenshot adds one; Email Report… opens a Mail draft
      to hello@pixelzen.app with the file (and the screenshot) attached, and nothing goes until you press Send
- [ ] Signed out for real (Claude Code or Codex): "… is signed out" → Sign in opens Terminal; once signed in, the
      request goes again by itself
- [ ] Engine not installed (Codex removed, ChatGPT chosen): "Codex isn't installed" → Install runs in Terminal, then
      the request goes; Use Claude finishes it there instead
- [ ] A request the engine refuses for its usage policy: "… won't help with that" → Explain instead gives the
      general idea, in plain words
- [ ] A really full disk (under 1 GB free): "Your Mac's disk is full" within 15 s at rest → Free up space opens
      Storage; not said again for 4 hours unless it halves
- [ ] Wi-Fi on, but the engine blocked (a firewall, or a VPN that drops it): "Can't reach …" → Send again

## 6. Chrome and computer use

- [ ] "Open Chrome and go to example.com" opens it
- [ ] "What's on this page?" reads the page (Claude: Claude in Chrome; ChatGPT: screenshot / Zen tools)
- [ ] "Click the first link" clicks it
- [ ] ChatGPT asking to use an app shows "Let ChatGPT use Google Chrome?" in the notch; Allow lets it work and it isn't asked again this session
- [ ] Zen's own island and pet never appear in its screenshots

## 6b. Screen control (docs/zen/SCREEN-CONTROL-PLAN.md)

Harness: `Scripts/control-test.sh '<ControlAction JSON>'` (dev hooks on) runs an action inside the app; the test page is
`tests/fixtures/screen-control.html` (`open -g -a Safari tests/fixtures/screen-control.html`, use it within a minute).

- [ ] `{"name":"ui_elements","app":"Safari"}`: Page first with "— Continue Watching for Harsha", the three cards,
      fields; episodes only as far as the window shows; no "Hidden button"; Safari's own controls summed up
- [ ] Press "Open dialog": the answer says "A dialog opened." and lists Cancel / Delete under "Dialog"
- [ ] A number from an old list after the page changed: "That control is gone… Call ui_elements again."
- [ ] `type_into` the search field with another app in front: Safari comes forward, "It now reads …"
- [ ] `scope: "menu"` with `text: "full screen"`: the View menu's items
- [ ] `{"name":"screenshot","marks":true}`: numbered pink boxes on the front window's controls
- [ ] ChatGPT: "tick Autoplay and open Brooklyn Nine-Nine" on the test page in about 3 tool calls
- [ ] Chrome, by voice: "open Netflix, choose Harsha and play Brooklyn Nine-Nine from Continue Watching"
- [ ] ChatGPT clicks by coordinates (a canvas or video): no "dynamic tool request failed"
- [ ] Zen's own typing: `Scripts/typing-test.sh` (dev hooks on; don't type while it runs, and it puts a test window in
      full screen twice). Its rows: a window closed under it gets nothing ("No keys were sent. The window you were
      working in … is gone from the screen"), while one its own ⌘W closed hands the keys to the next; after a move to
      another Space nothing is typed ("The Mac moved to another Space"); typing under way stops when the Mac moves or
      its window closes; an app that takes 3 s to launch and 3 s more for its windows is waited for ("It took 6 s to
      open."), and what's typed next lands in it; a confirm card left up while another app comes to the front stops
      taking Return (`card: Return goes to the app in front`)
- [ ] Zen's own keys aren't yours: `Scripts/hands-on-test.sh` (dev hooks on; leave the Mac alone for half a minute,
      about 15 s, silent). Zen's → and " ok" leave when you last pressed something (dev hook `handsOn`) where it was,
      while Zen's and the system's count move; a key the script sends (another process, as yours would be) counts at
      once; with a confirm card up, Return still answers it after Zen's →, and goes to the app in front after the
      script's
- [ ] By hand: lock the Mac (or let the screen saver start) while a task types: it stops ("the screen was locked"), and
      nothing reaches the password field
- [ ] By hand: open_application on an app downloaded from the internet, the first time: Zen waits while macOS asks,
      and either goes on once you click Open or says it hasn't started ("macOS may be asking about it")
- [ ] What's in front goes with each spoken request (FOUNDATION-PLAN §10): `Scripts/context-test.sh --browsers` (dev
      hooks on, the Mac unlocked; it brings a test app in front, so leave the Mac alone for a minute): every row ✔,
      a password field and a password manager never read, every read under 150 ms, an address from each browser open
- [ ] `Scripts/context-test.sh --live`: with the note, the answers about the window, its file, the text and the
      selection are right without a screenshot; set against the runs without it (latency, steps, screenshots). The
      clipboard is as it was afterwards
- [ ] `Scripts/clipboard-test.sh` (dev hooks on; leave the Mac alone for half a minute): after Zen's ⌘C, writing back
      "The clipboard has no text." puts back the image that was there, a newer copy is left alone, text written back
      is written; your own clipboard and the app in front are as they were afterwards
- [ ] By hand: "what's this?" in Safari, Chrome, Mail, Notes and VS Code answers about the page, mail, note or file in
      front; the Threads window shows "On screen: <app> · <window>" above the request; with Mac control off, or the
      Mac locked, requests carry no note (zen.log has no `context:` line)

## 7. Trust

- [ ] Ask for risky (default): moving files to the Trash, sending messages/email, git push, sudo show Skip / Allow; Esc skips, "yes"/"no" by voice
- [ ] Enter allows ("Allow ↵") while you're waiting for Zen: no key or click since you last asked it. Start typing in
      another app before the card comes up: it says "Allow", Enter goes to your app, and a click (or the talk key and
      "yes") answers. With the card up, swipe to another desktop (or let an app come forward): "Allow ↵" goes, and
      Enter is that app's
- [ ] A long request (a whole email, a long command) scrolls on the card; nothing of it is cut
- [ ] Read-only: Zen can look and answer but refuses changes
- [ ] Full: no confirm cards; deleted files still go to the Trash
- [ ] Your own "Always ask before" phrase triggers a card
- [ ] A task's card says "Your answer counts for the rest of this task": a task that trashes three files asks once;
      Skip on its email card and it doesn't try email again. Another task, the conversation, and the same task asked
      something new after it finished each ask again. Paying asks every time you allow it ("every time" on the card).
      A task carried on after a cut-off asks before each risky step. On ChatGPT at Ask for risky, a task's plain
      commands ask once ("Allow this Codex action?"). Automated: `bun test` (`approvals`, `claude-tasks`,
      `codex-tasks`)
- [ ] Allow a task's press on Send, then change the window under the card before you answer (close it, or let the
      button's label change): nothing is pressed, and the task is told to look again

## 8. Tasks

- [ ] "In the background, …" or a long request starts a task; the notch shows it working
- [ ] Task card → detail: steps, Message task, Stop
- [ ] Task done: "TASK DONE" card, read aloud, Show steps opens it
- [ ] Quit Zen (or `kill -9` its brain) while a task runs: its card says Interrupted, "Cut off after step N" with the
      steps, Continue and Discard, and one "Task cut off" card says so once (Zen says it aloud too, unless silent;
      a press on the card stops the voice). Continue carries it on where it stopped
      and asks before anything it may already have done (an email, a move); Discard leaves it Stopped. A task carries
      on only on the engine it ran on (its card's dot: amber Claude, mint ChatGPT): on the other engine the card says
      which one to switch to, and so does Continue. Automated: `Scripts/task-test.sh` (the brain alone, Continue/Discard
      with a stand-in for Claude Code, the running app's cards on both engines, and part 5 on both engines)
- [ ] On ChatGPT: "in the background, write three haikus into a file in a new folder on my Desktop" starts a task
      (its card's dot is mint and its detail says ChatGPT); "also add a title to each" while it works reaches it;
      "what are my tasks?" lists it; Stop on its card stops it at once. Start another, quit Zen while it works, reopen:
      Continue carries it on in the same thread and asks before anything it may already have done. The Threads window
      shows each task with "Task on ChatGPT". Automated: `Scripts/task-test.sh` part 5 (20 scripted tasks per engine,
      killed, quit, discarded, stopped and cut off from the network at random moments)
- [ ] Your turn (each engine): a task that meets a sign-in ("read the page at … and tell me what it says", on a page
      that needs one) shows a "Your turn" card, said once: what it needs, Open (the page, named by its site, or the
      app) and Done; its island card says "Your turn" with Open, Done and Stop. Open keeps the card up. Sign in, then
      Done (or say "done", or "I'm done"): the task checks and carries on. Take more than 2 minutes over it once on
      each engine: the task still waits, and nothing comes back from it until Done (Claude Code would move a longer
      call to the background). Leave one waiting: the card comes back,
      unsaid, at 15, 30 and 45 minutes, and after an hour the task ends saying what's left. Stop while it waits: the
      card goes. Automated: `bun Scripts/your-turn-test.ts` (the stand-ins, both engines) and `… live` (the running
      dev build, both engines, on a sign-in wall it serves; `ZEN_LIVE_HOLD_MINUTES=5` leaves each card up first)
- [ ] Network: turn Wi-Fi off while a task works (each engine): it ends Failed and says so, and nothing more happens.
      Wi-Fi back on, "carry on with it": it goes on without redoing what it did
- [ ] Sleep: close the lid while a task works, open it a minute later (each engine): the task finished, or its card
      says where it is (still working, or Failed with the reason); nothing is done twice
- [ ] Stop a task while it clicks or types (Stop on its card, "stop", or Esc while "Zen is using your screen" shows):
      nothing more happens on screen, not even a click already on its way; the log says `refused` for anything it
      still asked for. Esc with a card open closes the card and leaves the task running. Two tasks that both type
      never mix their typing: the second's card says "Waiting for the screen" until the first is done (or has left
      the mouse and keyboard alone for 20 s). Your own request while a task works goes first; the task waits for your
      turn to end. Automated: `Scripts/task-test.sh` (the running app's refusals and Esc, then part 4: 20 Stops, two
      typists and your request, against the brain with a stand-in for Claude Code)

## 9. Desktop Zen (the pet)

- [ ] Pop out / drag Zen down from the notch / say "come out": Zen falls out and lands
- [ ] It sits on the front window or the Dock, follows windows, holds still while anything beside it is open
- [ ] Hover does nothing; right-click / two-finger tap / Control-click shows Talk · Open · Threads · Notch · •••;
      with Zen by the left or right edge the bar stays whole on the screen, and with Zen at the top it shows below
- [ ] Click opens the conversation beside Zen, a second click folds it; double-click opens Threads
- [ ] While the conversation is open, listening, mic warnings and Allow/Skip show inside it (above the composer),
      not as a second window; Esc still answers Skip, and Enter Allow while you're waiting for Zen
- [ ] While Zen is out: listening, replies, Allow/Skip and work all show beside it, never at the notch
- [ ] Drag the bubble (by its header) and the conversation card (by its top bar): they stay where you put them
- [ ] Working face while it works, a little hop when a task finishes, naps after 5 idle minutes, dizzy when shaken
- [ ] Full-screen app (Chrome, a video): Zen stays visible at the bottom of the screen
- [ ] With "Hide over full-screen apps" on: Zen moves to a free display; all displays full screen → hides
- [ ] Card beside Zen shows "Notch" (not "Pop out"); it sends Zen home
- [ ] Screen sharing / mirroring → Zen hides
- [ ] "Back to the notch" (bar, menu or voice): Zen flies up into the notch

## 10. Menu bar, Settings, updates

- [ ] Menu bar: pixel eyes; menu shows status, Engine, Pause for 1 hour, Settings, Quit
- [ ] Pause: fn/⌥ ignored, "PAUSED · N MIN", Resume works
- [ ] Settings: all seven panes open and save; menu bar icon toggle hides the icon
- [ ] Settings → Voice → Speed: the slider runs 0.75× to 1.5× in 0.05 steps, with Kokoro and with the macOS voice;
      Play and the next reply come at that speed; a speed chosen before 1.1 (Kokoro's own) is kept.
      `Scripts/voice-speed-test.sh` passes (each voice at 0.75×, 1.25× and 1.5× within 8 % of its speed)
- [ ] Settings by voice, no AI (each logs `setting: …`; Settings shows the change at once): "talk slower" → "Okay,
      slower." at the slower speed, again down to "This is as slow as I go."; "talk faster", "normal speed"; said over
      a reply, the rest of it goes on at the new pace. "Turn on Hey Zen" / "turn off Hey Zen". "Be quiet for an hour"
      → silent mode with "Quiet until …" on screen and in Settings (also after a relaunch), back to speaking by itself
      then; "you can talk again" ends it early; switching silent mode by hand drops the time. "Pause for 15 minutes" →
      PAUSED · 15 MIN. "Use ChatGPT" switches engines, as before. "Be quiet" and "stop talking" alone still stop Zen.
      `Scripts/settings-voice-test.sh` passes (`--aloud` adds "you can talk again", said out loud)
- [ ] A muted Mac, or one turned all the way down: a reply, one that waited out of sight, and "what time is it" stay on
      screen with "Your Mac is muted", Copy and Turn sound up, and nothing is said; Turn sound up unmutes (a volume at
      zero comes up to half) and says the reply; Copy copies it. Silent mode shows replies as before. Headphones that
      aren't muted while the speakers are: said as usual. `Scripts/muted-test.sh` passes (`--aloud` adds silent mode's
      chime and Turn sound up, out loud)
- [ ] On a real call (Zoom, Meet in Chrome, FaceTime, Teams) or with a display mirrored: a reply that waited stays on
      screen with "You're on a call" (or "Your screen is mirrored"), Say it and Copy, and isn't said; a task done, cut
      off or waiting for you shows its card with no chime and isn't said; the pet stays quiet; what you ask Zen is
      answered out loud as always. Recording in QuickTime, GarageBand or OBS, or FaceTime only open, doesn't count.
      `Scripts/calls-test.sh` passes (`--aloud` adds Say it, a reply with no call, and "what time is it" on a call,
      out loud)
- [ ] After an update (or with `lastSeenVersion` taken out of config.json and a version that has a changelog entry): a
      "New in …" card once, at rest, with the release's title, the first sentence of its first change, See what's new
      (the site's changelog at that version) and OK; not again at the next launch; none on a new install or a dev
      build. Dev hook `whatsNew {version}` shows it for any version in the changelog. `Scripts/whats-new-test.sh`
      passes
- [ ] Account shows the current version, Support, Acknowledgements (opens the list); no GitHub or open-source wording anywhere
- [ ] Settings → Account → Check for updates: spinner, then an answer under the button (up to date, downloading,
      ready with Restart, or Download / Renew)
- [ ] Menu → License…: plan, email, updates-until date; Deactivate this Mac frees the slot
- [ ] Update install (local feed, docs/zen/UPDATES.md): finds the newer build, shows "… is ready" with
      Restart / Later, installs, relaunches, says "Zen updated" (or shows What's new, for a version in the
      changelog), permissions intact

## 11. Robustness

- [ ] Open the DMG copy while the installed one runs: only one Zen (the newer build wins, even over a frozen copy:
      "launch: the older copy didn't quit; stopping it")
- [ ] Freeze: `ZEN_WATCHDOG_TEST_FREEZE=12 /Applications/PixelZen.app/Contents/MacOS/PixelZen` (quit Zen first)
      blocks the main thread 20 s after launch. Within ~11 s the log shows `watchdog: … stuck for 8.0 s`, a sample in
      `~/.pixelzen/hangs` whose main thread is in `MainThreadWatchdog.start()`, and a fresh `zen: ready` that
      doesn't freeze again. Clear `~/.pixelzen/hangs` afterwards (it counts restarts: 3 in 10 minutes, then Zen quits)
- [ ] Talk through WH-1000XM5 / AirPods (call mode) 10+ times, follow-ups included: no freeze (1.0.8 deadlocked here)
- [ ] Close the lid while Zen listens hands-free, wake: Zen is idle, not "listening"
- [ ] `claude` installed with npm under nvm (no Homebrew): setup finds it
- [ ] Quit Zen (menu → Quit), then force-quit it (Activity Monitor) on the next launch: each time, within 5 s there's no
      `zen-brain` or `codex app-server` left (`ps -axo pid,ppid,pcpu,command | grep -e zen-brain -e app-server`), and
      none at 100 % CPU. Before 1.0.19 a brain that wrote a line after its app had gone spun a core for good

- [ ] Leave running 8+ hours: memory and CPU stay low (Activity Monitor), no repeated permission prompts
- [ ] Sleep / wake, plug / unplug displays, switch Bluetooth headsets: island and pet re-place themselves
- [ ] Wi-Fi off: request is queued ("1 QUEUED") and sent when back online
- [ ] macOS Reduce Motion on: no bouncing, fades instead

## 11b. Idle CPU and Settings stress (dev hooks, `defaults write com.pixelzen.app ZenDevHooks -bool true`)

Post actions with `com.pixelzen.app.action` (a distributed notification, `userInfo.action` plus string arguments).

- [ ] **Idle CPU under 1%**: with nothing going on for a minute (Hey Zen and the pet off), `ps -o time=` over 60 s.
      1.0.12 sat at 5 to 7%: the hidden voice bar, notch card and pet bubble kept animating behind the scenes.
- [ ] **Nothing redraws at idle**: `countLayouts` (`seconds`) logs `dev layouts in N s: <window>: <count>`, and
      `windows` names each window. At idle it should say `none`.
- [ ] **A card that waits costs nothing**: once Zen has had 10 s on a card that waits for you ("Task done", "Task
      cut off", a question), nothing redraws, also with a task's pill hidden behind the card. 1.0.19 spent 8 to 13 %
      of the CPU for as long as such a card was up. Automated, with the idle check: `Scripts/idle-test.sh` (a silent
      preview card and a pretend task; under 1.5 % and `none` in each case).
- [ ] **Settings survive rapid changes**: `setConfig` (`json`: part of a config) changes settings the way the Settings
      window does. Send a few hundred random ones (engine, Hey Zen, pet, trust, talk key, mic, island, voice) 50 ms
      apart, then a "slider" of 120 steps 8 ms apart: same process, one `zen-brain`, the last slider value in
      config.json, `countLayouts` still `none`, idle CPU back under 1%. Save config.json first and send it back
      after (with `"microphone": null` if it had none).
- [ ] `openMenu` opens the menu bar menu (for a screenshot); `openSettings` (`pane`) and `closeWindow` drive the window.
- [ ] **Memory on both engines**: Claude "remember my favourite fruit is mango" writes a file in ~/.pixelzen/memory;
      switch to ChatGPT, "what's my favourite fruit?" says mango; "forget my favourite fruit" removes it and its
      MEMORY.md line.
- [ ] **Answer style on both engines**: "from now on, give me the yes or no first" (or "shorter answers", "simpler
      words") saves "Answer style" in Settings → Memory (answer-style.md) through the `answer_style` tool, and no other
      memory; a new conversation on either engine follows it; "answer the usual way again" drops it (to the Trash), and
      so does Forget in Settings → Memory. "Say that more simply" alone changes only that answer.
      `Scripts/answer-style-test.sh` passes (it uses the AI: two short requests on each engine)

## Before selling

- Dodo Payments connected (`pixelzen.app/api/health` shows `"checkout":true,"webhooks":true`), then one real
  purchase end to end: checkout → receipt email with key → activate → Manage my Macs
- Apple Developer ID certificate, then `./release.sh` without `--beta` (signs, notarizes, staples, uploads, publishes)
- Real support inbox at support@pixelzen.app; legal review of Terms, Privacy and the 30-day refund
