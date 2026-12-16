# 1.1 Foundation: the build plan

Started 5 December 2026. This turns [PIXELZEN-ROADMAP.md](PIXELZEN-ROADMAP.md) §6 ("Zen never lets you down") into work
packages. Each package says what's wrong today (with the code), what changes, how it's tested, and when it's done. A
package lands only when its tests pass and nothing in [TESTING.md](TESTING.md) got worse.

## The rules

**What PixelZen keeps** (roadmap §4): data stays in `~/.pixelzen`; voice runs on the Mac with open-source models; no
meters; Zen never watches; risky actions ask first; work starts only when asked; text on a page can't give Zen orders;
idle CPU stays at or below 0.5%; new bets are narrow; every release passes TESTING.md and its phase's "Done when".

**How the work is done:**

1. **One package at a time.** It's finished (code, tests, live check) before the next starts, so a half-built idea never
   ships.
2. **Decisions are pure and tested.** Each "what should happen" lives in a small type with no side effects (like
   `TypingTarget` and `OpenedApp` today), covered by unit tests. The code that touches the Mac stays thin.
3. **Saved files only grow.** Anything written to `~/.pixelzen` must still load in older and newer versions.
   Tests load fixtures of today's files.
4. **Every new behaviour logs one line** a harness can wait for (`dictation: …`, `task …`).
5. **Every live check has a harness.** A dev hook (only in local builds, `ZEN_DEV_HOOKS`) and a `Scripts/*-test.sh`
   that prints OK or what went wrong. Unit tests alone don't count for anything that touches Accessibility, audio or
   the engines.
6. **No regressions.** Before a release: `./test.sh` (TypeScript check, bun tests, Swift format lint, Swift tests), the
   TESTING.md sections the change touches, the click test, and the idle CPU check (11b).
7. **Releases.** A point release (1.0.19, 1.0.20…) on Thursdays with what's finished, built and tested as above, and
   published only with your go-ahead. 1.1 is the themed release on 23 December.
8. **Disk.** `release.sh` needs 3 GB free and the debug test build about 1 GB. Check before building. Free space only
   by deleting what rebuilds itself (`.build` products, the clang module cache), and say what was deleted.

## Order

| # | Package | Roadmap item | Week | Ships in |
| --- | --- | --- | --- | --- |
| 1 | Dictation lands where you meant it | 1 | 1 | 1.1 |
| 2 | Honest task records | 2 | 1 | 1.1 |
| 3 | Interrupted tasks come back, with Continue | 2 | 1–2 | 1.1 |
| 4 | Stop means stop; one task owns the mouse and keyboard | 2 | 2 | 1.1 |
| 5 | Tasks on ChatGPT | 2 | 1–2 | 1.1 |
| 6 | Your turn (sign-ins, codes, payments); approvals per task | 2 | 2 | 1.1 |
| 7 | Zen's own typing: slow launches, Spaces, closed windows, cards left open | 1 | 2 | 1.1 |
| 8 | Failures that explain themselves; Report a problem | 4 | 2–3 | 1.1 |
| 9 | Hearing you on every setup | 3 | 3 | 1.1 |
| 10 | The context pack | 5 | 3 | 1.1 |
| 11 | Small things: What's new, voice speed, settings by voice, answer style, muted Mac, real calls | 6 | 3 | 1.1 |
| 12 | The camera-island MacBook Pro (built without the hardware; checked on it when it arrives) | 7 | 3 | 1.1 |

Packages 1 and 2 fix two of the three defects found on 4 December. Package 5 fixes the third.

**Versions, as it went (6 December).** The plan first put packages 1–2 in 1.0.19 and 3–5 in 1.0.20. 1.0.19 (140)
went out instead as 1.0.18's app plus the brain-leak fix alone (tag `v1.0.19`, branch `release/1.0.19`). All twelve
packages were built and tested together on `zen/m0-foundation` and shipped together as **1.1.0 (build 141)** on
6 December 2026 (tag `v1.1.0`), with `site/changelog.json` updated from `"upcoming"` to the released build and date, and
`pixelzen.app` updated accordingly. Real camera-island hardware verification (the six checks in §12) remains tracked for
when the hardware arrives.

---

## 1. Dictation lands where you meant it

**Today.** `startDictating()` ([controller.swift](../../src/swift/app/controller.swift)) keeps only the front app's
name. When the words are ready, `paste(dictation:app:)` calls `Paster.paste`, which presses ⌘V into whatever is in
front. Switch apps while Zen finishes and your words go to the wrong place, Return included if it's a chat box. A
password field gets the paste like any other field. In a terminal, a line break in the text runs it as a command.

**Change.**

- When dictation starts, Zen notes **where you are**: the app (pid, name, bundle id), its front window, and the focused
  field through Accessibility, with whether it's a password field.
- When the words are ready, Zen checks again:
  - **Same app, same window, same field** → paste, as today.
  - **The app is still open but something else is in front** (another app, window or field) → nothing is pasted. The
    island holds the words on a card: "Paste into Notes" and "Copy". Paste into Notes brings that window back, puts
    the cursor in the field, checks it's really there, and pastes.
  - **The app has quit** → the card offers Copy only.
  - **A password field** (when you started or now) → never pasted. The card offers Copy.
  - **No field could be read** (an app without Accessibility support) → the app and window decide, as today, but only
    if they're the same ones.
- **Terminals** (Terminal, iTerm2, Warp, Ghostty, kitty, Alacritty, WezTerm, Hyper, and VS Code's terminal pane):
  line breaks and tabs become spaces and control characters are dropped before pasting, so dictation can never run a
  command.
- The words always go to the dictation history first (⌥⇧V pastes them again), whatever happens. The one exception:
  words begun in a password field are never kept, logged or shown on the card (Copy marks them concealed for
  clipboard managers).

**Design.**

- `DictationTarget` (new, `src/swift/dictation/dictation-target.swift`): what was in front (pid, name, bundle id, its
  front window's number), and through Accessibility the focused window and field, `isSecure`, and whether the field
  calls itself a terminal. `capture()` reads the cheap part on the main thread at key-down; the Accessibility part
  runs just after on a background queue with a 0.25 s timeout, so a stuck app can't hold Zen up (the dictation key
  starts a capture on every press, fn shortcuts included). Nothing is switched on in the app (no AXManualAccessibility:
  VS Code takes it for a screen reader). Zen's own windows aren't read through Accessibility (the answer would wait on
  Zen's main thread).
- `DictationTarget.decide(_ facts:) -> Decision` (pure): `.paste`, `.hold(.otherApp | .otherWindow | .otherField)`,
  `.copyOnly(.password | .locked | .appQuit | .windowClosed)`, from `Facts` the thin layer reads when the words are
  ready (same app, same window by Accessibility's focused window or else the window number, the window still open,
  the same field, a password field then or now, the screen locked). A field that's gone (a page drew it again) counts
  as unknown, not as moved.
- `DictationText.forTerminal(_:)` (pure): the cleanup above.
- The card is a `HUDMoment` (primary Paste into …, secondary Copy). It stays up to 30 s and leaves quietly. It isn't
  shown over a card asking to allow something, or while you're talking again (the words are in the history then).
  Afterwards Zen's working bar comes back if it was working, and what waited to be shown is shown.
- Paste into … raises the window and the app through Accessibility (as computer control does, then the app is asked
  to come forward after 0.5 s), waits up to 2 s for it, puts the cursor back in the field and checks it's there, then
  pastes. If it can't, the words are copied and a notice says why.
- Log: `dictation: pasted into Notes`, `dictation: pasted into Notes (brought back)`,
  `dictation: held for Notes (another app is in front)` (or window, or field), `dictation: not pasted (password
  field)` (or `the screen is locked`, `Notes quit`, `its window closed`), `dictation: terminal line breaks made
  spaces`, `dictation: copied`.

**Tests.**

- Unit: every row of the decision table, including the edge cases (a window id that couldn't be read, a field that
  couldn't be read, the app quit, Zen itself in front). The terminal cleanup (CR, LF, CRLF, tabs, control characters,
  leading and trailing space).
- Harness `Scripts/dictation-test.sh` (dev hooks `dictate`: starts a dictation where you are and finishes it with given
  words after N seconds, without the mic; `pressCard`: presses the card's button). What's dictated into is a small
  test app the script builds (`Scripts/dictation-test-app.swift`), in two copies, so the user's own documents are
  never touched and no Apple Events permission is needed: it says what its fields hold. The matrix: stay put
  (pasted), switch app, switch window, switch field (each held, then Paste into lands in the first field and nowhere
  else), close the window (Copy only; Copy puts the words on the clipboard), quit the app (Copy only), a password
  field (not pasted, not in zen.log, not in the history), a field that calls itself a terminal (one line). It prints ✔
  or ✘ per row. The dev hook `focusedText` reads the field with the cursor in any app, for the by-hand Terminal and
  VS Code checks.
- By hand: TESTING.md §2 dictation lines; Notes → Slack and Notes → Chrome while Zen finishes; Mail compose; VS Code
  editor and its terminal.

**Done when.** The harness passes 10 times in a row, and the by-hand rows pass. (The roadmap's 100-run matrix across
Notes, Mail, Slack, Chrome, Terminal and VS Code runs before 1.1.)

---

## 2. Honest task records

**Today.** `~/.pixelzen/tasks.jsonl` ([tasks.ts](../../src/typescript/tasks.ts)) records a task's id, name, session and
thread, never its state. `loadTasks` ([session.ts](../../src/typescript/session.ts)) brings every task back as `done`,
so a job cut off by a crash looks finished. States are only running, done, failed and stopped.

**Change.**

- A task's **state is saved every time it changes**, before anything else happens: `queued`, `running`, `waiting`
  (for you), `paused`, `interrupted`, `stopped`, `failed`, `done`. Each state line has the time, and when there is
  one, the last error and the step it was on.
- **Steps are saved as they finish** (`step` lines: number and label), so "step 4 of 7" means something.
- On launch, a task whose last state was `running`, `queued` or `waiting` becomes `interrupted`: the brain stopped
  under it.
- Old records with no state line load as **"Outcome unknown"**, not "Done".
- The app shows the new states on task cards and in the Threads window: Interrupted, Waiting for you, Outcome unknown.

**Design.**

- `tasks.jsonl` stays append-only and keeps its record lines. New kinds of line sit beside them:
  `{taskId, state, at, error?}` and `{taskId, step, label, at}`. `loadTaskRecords` folds them into one record per
  task. Unknown lines are skipped, so an older PixelZen still loads a newer file.
- Lines are written in order through one queue, so a state is never written before the record it belongs to.
- The file is compacted when it passes 1 MB (latest record, state and the last 50 steps per task, written to a
  temporary file and renamed into place).
- Swift: `BrainBridge.TaskStatus` gets the new cases, and an unknown value decodes as `.unknown` instead of failing
  the whole event.

**Tests.**

- Bun, with fixture files: today's format only (→ Outcome unknown); a crash mid-task (→ interrupted); stopped,
  failed and done; a deleted task; a truncated last line; lines from a newer version; compaction keeps everything that
  matters and loads the same.
- Swift: decoding every state, and an unknown one.
- Live: a task, `kill -9` the brain, the app restarts it: the card says Interrupted, not Done and not gone.

**Done when.** Every fixture loads as expected, and after the kill the task shows Interrupted in the island and the
Threads window.

**As built (5 December).**

- `tasks.ts`: `TaskState`; four kinds of line told apart by their fields (record, state `{taskId, state, at, step?,
  error?}`, step `{taskId, step, tool, summary, at}`, deleted). A step keeps the tool and its summary rather than a
  label, so the app words it as its activity line does and a resume note can quote it. `foldTaskLines` (pure) gives one
  entry per task; `compactTaskLines` (pure) keeps the first and latest record, the latest state, the last 50 steps,
  every deleted line and every line of an unknown kind, in order, so the compacted file folds to the same tasks. All
  writes go through one queue. `loadTaskEntries` compacts past 1 MB (temporary file, renamed; skipped if the app added
  a line meanwhile), folds, and marks queued, running or waiting tasks interrupted (state line with the step, `task`
  event, log line `task <id> "<name>" interrupted: it was running when Zen's brain stopped`). It runs at every brain
  start, on ChatGPT too, so the file never says running for a brain that's gone. A paused task stays paused.
- `session.ts`: `setStatus` saves and announces every change (a task without a session yet gets its record and state
  together when the session starts). Steps are counted and saved when a tool call comes back. A task's confirm cards
  (Allow/Skip, a server's page) make it `waiting` until the last one is answered (`trust.ts` tells `session.ts`); a
  task stopped or finished meanwhile keeps that state. list_tasks says "interrupted", "waiting for the user", "outcome
  unknown".
- App: `BrainBridge.TaskStatus` has every state, unknown values decode as `.unknown`. Each change logs
  `task <id> [<name>]: <state>`. Island cards say "Waiting for you", "Queued", "Paused" while going and "Interrupted"
  (warn colour, bar not full, "Ended · 2m ago") when cut off. When the brain restarts, the cards it was running turn
  Interrupted instead of vanishing ("Tasks interrupted" card). The Threads window reads state lines: Working, Waiting
  for you, Done, Failed, Stopped, Interrupted, Outcome unknown (today's records).
- Tests: `tasks.test.ts` (15: every fixture above, compaction, write order), `session.test.ts` (5 scenarios against
  the fake Claude Code: states and steps saved in order, waiting for you, stopped while waiting, cut off and carried
  on), Swift (decoding every state and an unknown one, the index, the card wording, the island on a restart).
- Harness `Scripts/task-test.sh`: the built brain alone in a temporary HOME on both engines (cut-off tasks, a newer
  version's lines, compaction), and the running app (dev hooks `task` and `islandTasks`): a task card, `kill -9` of
  the brain, the card says Interrupted, a new brain starts, no ChatGPT helper is left behind.

---

## 3. Interrupted tasks come back, with Continue

**Today.** When the brain restarts, the app clears its tasks and says "Tasks stopped. Zen's brain restarted, so they
didn't finish." There's no way to carry on.

**Change.**

- After a crash, quit or restart, an interrupted task's card says **"Interrupted at step 4 of 7: Renaming the files"**,
  with **Continue** and **Discard**.
- **Continue** reopens the task's session with a short resume note: the goal, the steps already done, and a rule.
  Anything that may already have happened (an email sent, a file moved, a purchase) is checked first, or put to you
  with a confirm card, never simply done again.
- **Discard** marks it stopped.
- Zen says it once after launch ("A task was cut off: Renaming the files. Continue?") and doesn't nag.

**Tests.**

- Bun: the resume note from a record (goal, steps, the rule).
- Harness `Scripts/task-test.sh`: a scripted task that writes numbered files one at a time, the brain killed at a
  random step, then Continue. It checks no file is written twice, the task ends `done`, and Discard leaves it
  `stopped`. Ten runs.

**Done when.** Ten random kills end in the right state with no duplicate files.

**As built (5 December).**

- Brain (`tasks.ts`, `session.ts`, `trust.ts`): a task's record keeps its brief (first 2,000 characters). A task found
  cut off comes back `interrupted` with how far it got and its last 8 steps (tool and summary). **Continue**
  (`continueTask {job}`) reopens its session with a note: that Zen restarted and it was cut off, the brief, the last 15
  steps done (or that none had finished), and the rule: check what's already done (files, folders, pages, sent mail)
  and carry on from there; never repeat what can't be undone (a message or email, a payment, a post, a deletion)
  without checking it didn't happen. Until that run ends, the trust hook asks before any risky step, even at full
  trust ("This task was cut off, so Zen asks before sending email again: it may have happened already."). **Discard**
  (`discardTask {job}`) saves it `stopped`. A task that isn't interrupted any more (its card was behind) is said as it
  is instead. On ChatGPT, Continue answers "Tasks run on Claude. Switch to Claude to carry this one on."; Discard
  works.
- App: the card says Interrupted, "Cut off after step N" (or "before its first step") and the steps it had done, with
  Continue and Discard (island and Threads window; the composer says "Tell … how to carry on…"). When the brain is
  ready it shows one card for all of them, once: "Task cut off · Zen restarted in the middle of it, after step 3.
  Carry it on where it stopped?" (Continue / Not now; "N tasks cut off" with Continue all; on ChatGPT, OK and how to
  carry it on). Cards the brain never saved (it was killed before they began) say Interrupted without Continue, and a
  "Task interrupted … Ask again." card. Zen also says it, once, as the card shows ("A task was cut off when I
  restarted: Rename the files. Press Continue to carry it on."; on ChatGPT, to switch to Claude), unless Zen is silent
  or you just said stop. It points at the card rather than asking, since Zen isn't listening for an answer, and a
  press on the card stops the voice. The plan's "step 4 of 7: Renaming the files" isn't possible: a task doesn't know
  its step count ahead.
- Found by the harness, and fixed:
  1. A quit just after a task finished lost its "done": the brain exited before its queued write, the next launch
     found it running and offered to carry on finished work (2 of 10 runs). The brain now waits (up to 2 s) for the
     task file before it exits.
  2. After a crash, the resumed session had no record of the cut-off turn: the SDK saved transcript lines to Zen's
     archive only at the end of a turn, so Claude didn't know what it had been asked or done (only the note told it).
     `sessionStoreFlush: 'eager'` saves each line as it comes; a resume now gets everything up to the kill.
  3. (Older than this package.) To resume, the SDK copies the transcript and the Claude login into a
     `claude-resume-*` folder in the temporary folder, and removes it only after Claude Code exits, which a quitting
     or crashing brain never waited for: 77 were left on this Mac, 76 with a copy of the login. The brain removes the
     ones Zen's sessions left as it starts (made before it started, holding a session in Zen's archive) and its own
     as it closes. Another app's are never touched. (macOS's nightly clean-up of the temporary folder, at 3:35, empties
     files there older than three days: by the morning of 5 December 73 of the 77 were empty and 4 still held the
     login. All 77 were removed that day, with the user's OK.)
     Found while testing package 4 (one Continue run in 50 or so): closing, the brain looked at its folders while the
     SDK was removing one, saw no transcript there any more, left it to the SDK, and exited half-way through the
     SDK's removal. An empty `projects` folder was left, which nothing said was Zen's (with a real login, possibly
     still its copy). Now, closing, the brain notes its folders before its sessions close, waits up to 1.5 s for the
     SDK to remove them, removes what's still there itself, and only then exits (`removeResumeFoldersOnClose`). Any
     brain also removes a folder that has no transcript and is more than 10 s old, whoever made it: the SDK writes
     the transcript first, the moment it makes one, so such a folder is a removal cut short.
- Resume needs the transcript in Zen's archive: without it the SDK quietly starts a new session (no `--resume`),
  which is why the note carries the brief.
- Tests: `tasks.test.ts` (brief kept and cut, steps shown, the note, Discard), `trust.test.ts` (asks while carrying on,
  at every level), `session.test.ts` (Continue with the note and the confirm card, Discard, against the fake Claude
  Code), `thread-archive.test.ts` (the resume-folder sweep), Swift (`CutOffNotice` words, island cards for a cut-off
  task, decoding steps), and click-test cases for the card's Continue and Discard.
- Harness: `Scripts/task-test.sh` part 2 runs `Scripts/task-continue-test.ts`: the built brain in a temporary HOME
  drives `Scripts/scripted-claude.ts`, a stand-in for Claude Code that speaks the SDK's protocol (hooks, transcript
  mirroring, `--resume`), so the brain, the SDK and Zen's trust hook run for real with no Claude and no network. It
  writes six files in two goes each (a kill can land half-way) and "sends" a summary behind a command Zen counts as
  email. The brain is killed at a random moment (and again while carrying on in every fourth run), then Continue or
  Discard. Checks: every file whole and written once, the summary sent once and asked about if sent after the kill,
  the task saved `done` (or `stopped`), the same session resumed with its history, the note sent, the archive kept
  the turn, and no resume folder left. 10 Continue and 3 Discard runs, three times over: all passed. Part 1 checks
  the start-up sweep on both engines; part 3 checks the running app's cards with dev hooks `task` (now with step and
  steps), `tellCutOff`, `pressTask` and `islandTasks` (which now lists buttons and steps).
- Live (1.0.19 (144), ChatGPT): the app part passed; click test passed but for the pet bar's Talk (see below); idle CPU
  0.2–0.3 % app, 0.0 % brain.
- Live again (1.0.19 (145), ChatGPT, with the spoken notice and the two fixes below): `Scripts/task-test.sh all`
  passed, 169 checks (both engines, 10 Continue and 3 Discard runs, the app's cards, the notice said once); the click
  test passed, all 16 cases, right after a launch without hovering the notch; idle CPU 0.20 % app, 0.00 % brain. Its
  brain runs the sweep: no resume folder is left.
- Not from this package, found while testing, and fixed in 1.0.19 (145):
  - Right after a launch, the click test's search of Zen's accessibility tree met the application again below the
    top: the tree contained itself, the walk went round it to its depth limit, branching at every level, and kept the
    main thread busy until the watchdog restarted Zen (twice). The walk now visits each element once and skips the
    application below the top. An outside probe right after a launch found no loop (10 elements, none twice), so it
    looks like what Zen's own process sees of itself rather than what screen readers see.
  - The pet's right-click bar was centred over Zen without being kept on screen: with Zen by the left edge it started
    at x = -61.5 and Talk was off-screen (click test: "pet bar Talk: CLICK LOST"). `PetGeometry.barOrigin` keeps it
    whole: it slides along an edge, and goes below Zen when there's no room above (6 unit tests).

---

## 4. Stop means stop; one task owns the mouse and keyboard

**Today.** Stopping a task closes its session, and the app drops that task's queued clicks
(`computer.cancel(owner:)`). A tool call already on its way can still arrive after the stop, and two tasks can use
the mouse at once.

**Change.**

- After Stop, the brain refuses any screen or keyboard action from that task, and the app refuses any that arrive
  anyway. A refused action is logged, not done.
- **One task at a time owns the mouse and keyboard.** Another task that wants them waits ("Waiting for the screen")
  and gets them when the first finishes or has been idle for 20 seconds. Your own talk-key requests always come first.
- Esc while Zen uses the screen stops the task doing it, as today, now with the same guarantee.

**Design.** `ScreenLease` (pure, tested): who holds it, who waits, when it's free. `ControlGate` in the app: stopped
jobs are refused until continued.

**Tests.** Unit tests for the lease and the gate. Harness: a task that clicks every 2 s, then Stop: no click logged
after the stop. Two tasks that both type: the text never interleaves.

**Done when.** 0 actions after Stop in 20 runs; never two tasks typing at once.

**As built (5 December).**

- Brain (`screen-lease.ts`, `control.ts`, `session.ts`, `codex.ts`): `ScreenLease` (pure) says who has the mouse and
  keyboard and who waits, first come first served. A task has them until it ends or is stopped, or until it has left
  them alone for 20 seconds (counted from the end of its last action; one under way, however long, is using them)
  while another waits; with nobody waiting it keeps them through a pause. What counts: clicks, drags, mouse moves, scrolls, typing, keys, `press`, `type_into`,
  opening apps, `mac_control` and batches. Looking (screenshots, lists, reading text, the pointer's position), the
  clipboard, waiting and letting go of the mouse button never wait. Your own request never waits: it takes them from
  a task, which waits until your turn ends (the brain's `idle`, on both engines) or you've left them alone 20 seconds.
  A task that waits says so on its card ("Waiting for the screen", a `tool` event `mcp__zen__wait_for_screen`) and
  goes back to what it's doing once it has them; logged `task X: waiting for the screen (task Y has it)` and
  `has the screen after N s`.
- Stop, in the brain: a task stopped, found cut off or ended (done, or failed when its Claude Code went away) has
  everything it still asks of the Mac refused, not sent ("This task was stopped, so Zen did not do this. Stop here.",
  logged `task X: left_click refused, the task was stopped or had ended`); it lets go of the screen, and a call of
  its that was waiting for the screen gives up and leaves the line, so it can't click once the screen frees up.
  Carried on or messaged, it may act again.
- Stop, in the app: `ControlGate` (pure) shuts on a task the moment you stop it, before its brain has heard. What it
  asks for after that is refused, not done ("This was stopped, so Zen didn't do it.", logged `control left_click
  refused: task X was stopped`), until it's carried on: Continue or a message to it, or the brain saying it runs again
  after saying it stopped (the conversation messaged it). A "running" the brain sent before it heard of the stop
  opens nothing; after a brain restart, what the new one says counts. Your own request works the same way: a stop of
  everything (Esc while Zen works, "stop", the menu's Stop, a pause, a new or continued conversation, a brain
  restart) refuses what it still asks for until you ask Zen something new. Before, an action already on its way when
  you pressed Stop was done after it, and Stop on a task's card in the island only told the brain.
- Esc: the notice said "Zen is using your screen · <task> · Esc to stop", but Esc stopped only your own request
  working out of sight, and a task using the screen went on. Now Esc stops whatever used the screen in the last 6
  seconds (`EscapeStop`, pure): the task ("Task stopped"), your request working out of sight, or both; logged
  `esc: stops task X`. With a card open it closes the card first and the task goes on; with nothing using the screen
  it closes what's showing, as before. A stopped task's refused action no longer brings the notice back.
- Tests: `screen-lease.test.ts` (13), `control.test.ts` (4 new: a stopped task's action refused and nothing sent,
  then acting again once carried on; a second task waits, says so, and gets the screen when the first ends while
  looking never waits; your request never waits; a task stopped while it waits gives up and the next one goes on),
  and `session.test.ts` checks that a task whose Claude Code went away has a later click refused, with nothing sent.
  Swift: `ControlGateTests` (8), `EscapeStopTests` (6), and 3 new `ComputerControlTests` (refused after Stop until
  carried on, a "running" from before the stop, your request), with 2 older ones moved to the new rule.
- Harness: `Scripts/task-test.sh` part 4 runs `Scripts/screen-test.ts`: the built brain with the stand-in for Claude
  Code, which now clicks and types through Zen's own tools the way Claude Code calls an SDK server's tools (the SDK
  hands each call to Zen's in-process server), while the script plays the app. 20 Stops at random moments in a task
  clicking every 100 ms: no click reached the app once the brain said the task stopped, none came in between, and no
  later task had to wait (a stopped one lets go). Two tasks typing ten words each at once: never interleaved; the
  second's card said "Waiting for the screen" and it went on when the first was done. Your request (four typings)
  while a task clicked: done at once, the task did nothing during your turn and then finished all 25 clicks. A task
  stopped while it waited never typed. Run against the 1.0.19 (145) brain, the same script caught the interleaved
  typing (`abbaabababbab…`), the task clicking during your turn and the stopped waiter typing. Part 3 checks the
  running app with dev hooks (`control` now takes `job`, `pressTask` takes `stop`, and `escape` presses Esc): a
  task's action done, Stop, then refused and logged while another task goes on; a stale "running" changes nothing;
  the brain's "stopped" then "running" lets it act again; Esc stops nothing while no task uses the screen, and stops
  one that just did; your request after "stop" is refused until you ask again.
- Live (1.0.19 (147), ChatGPT): `Scripts/task-test.sh all` passed, 198 checks; click test 16/16; idle CPU 0.33 %
  app, 0.02 % brain, nothing redrawn. Done when: 0 actions after Stop in 20 runs, and never two tasks typing at once.
  Again on 1.0.19 (149), with ended tasks refused too and the resume-folder fix (§3): 198 checks, idle CPU 0.32 % /
  0.02 %, nothing redrawn; 40 more Continue runs left no resume folder. The click test's first run found none of
  the notch's cards (the app's accessibility tree showed no windows at that moment) and passed 16/16 when run again
  with nothing changed; it had passed after the same harness on 147, twice.
- Not covered live: Stop while a real Claude task types (the stand-in plays Claude Code; TESTING.md §8 by hand before
  release), and Esc while your own request works out of sight (no harness drives the brain's conversation from the
  app without a real engine; `EscapeStop` is unit-tested).

---

## 5. Tasks on ChatGPT

**Today.** Task tools live only in the Claude session. ChatGPT ([codex.ts](../../src/typescript/codex.ts)) has none,
so "in the background, …" on ChatGPT just runs in the conversation.

**Change.** On ChatGPT, start, follow up, list and stop tasks work as they do on Claude. Each task gets its own Codex
thread, events are routed by thread id only, and the card shows which engine runs it. Records, states, Continue and
Stop (packages 2 to 4) work the same.

**Design.** The task tools become engine-neutral (`tasks.ts` describes them once, each engine wraps them: the Agent
SDK's `tool()` for Claude, dynamic tools for Codex). A `CodexTask` runs a Codex thread on the shared app-server. The
first step checks whether the app-server runs turns on two threads at once. If it doesn't, ChatGPT tasks queue one
at a time, and the card says "Queued".

**Tests.** Bun: tool routing by thread id, with a fake app-server. Live: "in the background, write three haikus into a
file on my Desktop" on ChatGPT; a follow-up; Stop; a restart; Continue.

**Done when.** The roadmap's 20 scripted tasks per engine pass, with the brain killed at random steps, the network
dropped and the Mac put to sleep: every task ends in an accurate state, 0 actions after Stop, 0 duplicate side
effects, at least 18 of 20 correct.

**As built (5 December).**

- The probe: Codex's app-server (0.172) runs turns on two threads at once, so ChatGPT tasks don't queue.
- One board for both engines (`task-board.ts`): the records, states, Continue, Discard, Stop and the thread's notes
  of packages 2 to 4, behind a `TaskHost` (the engine this brain runs) and a `TaskRun` (one task's session). Each
  record says the engine it ran on (a record from before says nothing: Claude). On the other engine a task can be
  listed, stopped or discarded, not carried on: Zen says which engine to switch to. The task tools are described once
  (`tasks.ts`) and wrapped per engine: the Agent SDK's `tool()` for Claude, dynamic tools for Codex.
- `CodexTask` (`codex-task.ts`): each task is a thread of its own on the brain's one app-server, with Zen's own
  tools bound to it (its job), so its clicks and typing obey §4. A follow-up while it works is steered into its turn;
  otherwise it's queued for the next one. Its steps reach the card as Claude's do (`Bash` with the command,
  unwrapped from `zsh -lc`). Stop interrupts the turn; one that doesn't end is interrupted again after 4 s, and the
  app-server is restarted after 4 s more. A thread Codex no longer has is replaced by a fresh one; an app-server that
  dies mid-task fails it ("Sorry, my connection to ChatGPT failed.") and the next request starts a new one.
  Transcripts go to `~/.pixelzen/threads/<thread>.jsonl`, so the Threads window shows them.
- Carried on after a cut-off, a ChatGPT task asks before anything risky, as on Claude: its turns run with Codex's
  `untrusted` approval policy (per turn, which Codex keeps), and each command Codex asks about is put to Zen's rules
  (`riskyCodexAction`: the command and Codex's own reading of it, unwrapped); a risky one gets the same card. Until
  then: `never` at full access.
- Routing: everything Codex asks carries a thread id, and goes to whoever has that thread open, or is refused and
  logged (`codex: item/tool/call for thread X, which nothing in Zen has open: refused`). Before, an unmatched request
  went to the newest listener. Starting or messaging a task holds the conversation's speech (it's "on it").
- The app: the `task` event carries the engine (Claude from an older brain). Each card has the engine's dot (amber
  Claude, mint ChatGPT), and its detail names it. Continue only on the engine the task ran on: elsewhere its card
  says which engine to switch to, and Continue says so ("This task ran on Claude"). The "Task cut off" card goes by
  engine: Continue for this engine's tasks, how to carry on the others (one card for both, if some ran on each). The
  Threads window says "Task on ChatGPT" and shows Continue only on that engine. The voice bar names Zen's task and
  memory tools ("Starting a task"; they said "Clicking").
- Tests: `codex-tasks.test.ts` (16), the real brain with a stand-in app-server (`fixtures/fake-codex.ts`): start, a
  step, the record and transcript; three tasks at once, each request answered on its own thread and a stray one
  refused; a follow-up steered in, then one that reopens the thread; list, stop and bad arguments from the
  conversation; Stop with nothing after; killed, then Continue (`untrusted`, the note, a card for `rm` but not `ls`,
  then `never` again); a Claude task refused on ChatGPT; the app-server dying; approvals at "ask before risky"; a
  turn that ignores Stop; a thread Codex lost. Brain: 218 pass. Swift: 664 pass (the cut-off card by engine, the
  card's engine, the Threads window's engines, the tool labels).
- Harness: `Scripts/task-test.sh` part 5 runs `Scripts/task-chaos-test.ts`: the brain with a stand-in for each engine
  (`scripted-claude.ts`, and the new `scripted-codex.ts`, which speaks the app-server's protocol, asks before
  commands only as Codex's policy says, stops a command when interrupted and keeps its threads on disk). 20 scripted
  tasks per engine: killed (sometimes twice) or quit, then Continue; killed, then Discard; Stop at a random moment; the
  network dropped at a random file. From the source: Claude 20/20, ChatGPT 20/20, 259 checks. Part 3 checks the cards
  on both engines: the engine on each, the card for one that ran on the other engine (OK only), and one for both.
- Live (1.0.19 (150), ChatGPT, gpt-6.2-sol, writing into a scratch folder): `Scripts/task-test.sh all` passed, 469
  checks (part 5 against the built brain: Claude 20/20, ChatGPT 20/20). "In the background, write three haikus…"
  became a task on a thread of its own, said "underway", and was done in 22 s. A river-haiku task with pauses: a
  follow-up was steered into its running turn, "What tasks are running right now?" named it, and Stop ended its turn
  210 ms later; nothing was written in the 30 s after. A moon-haiku task, its brain killed after two of five files:
  the new brain found it cut off, the card was said aloud, Continue resumed the same thread with the note, and the
  task checked the folder and wrote files 3 to 5 only (1 and 2 untouched). Idle CPU 0.33 % app, 0.02 % brain,
  nothing redrawn.
- Found live, and fixed: carried on, that task asked "Move these to the Trash?" (92 s until someone answered) to
  write a file. Zen's rules counted any command containing "delete" as deleting, and Codex writes files through
  `tempfile.NamedTemporaryFile(delete=False)`. Python's temporary-file flags no longer count; every other "delete"
  still asks (`trust.ts`, mirrored in Swift, with tests). The click test's cut-off task ran on Claude, so on ChatGPT
  its detail rightly had no Continue: it now runs on the engine Zen is on.
- Again on 1.0.19 (151), with both fixes: the click test 16/16 (the cut-off task's Continue too), `task-test.sh all`
  469 checks (Claude 20/20, ChatGPT 20/20), Swift 664 pass. A star-haiku task, its brain killed after two of five
  files: the card was said, Continue resumed the same thread, files 3 to 5 were written (1 and 2 untouched) and it was
  done 45 s later, with no Trash card. Idle 0.37 % app, 0.02 % brain, nothing redrawn.
- Found, older than this package, and fixed straight after it (§11): a card that waits for you ("Task done" stays
  until you look, "Task cut off" until you answer) kept the voice bar redrawing, 8 to 13 % of the CPU for as long as
  it was up; behind it the hidden resting pill (alpha 0, so macOS calls it visible) redrew as often while a task ran.
- Not covered by a harness: the Mac put to sleep (TESTING.md §8, by hand) and a real network drop (the stand-ins play
  each engine's failure; by hand too). Not changed: a task cut off in the middle of its first command says "just as
  it began" on the card Zen says aloud (the brain counts finished steps) and "Cut off after step 1" on its card in the
  island (the app counts started ones), as since §3.

---

## 6. Your turn; approvals per task

- **Your turn.** When a task hits a sign-in, a 2FA code or a payment, it says so with an **Open** button (the app or
  page), waits in `waiting`, carries on when you say "done", and stops asking after an hour. The engines get a
  `needs_user` tool. Their prompts say when to use it.
- **Approvals** belong to one task and one kind of action, and stick for that task. After you approve, Zen checks
  the target again before acting.
- Tests: bun tests for approval scope; a live sign-in wall (a test page with a login form) on both engines.

**Today.** A task that meets a sign-in, a code or a payment can only give up, guess, or end with a question. Every
risky step asks on its own card, every time: a task that trashes 30 files asks 30 times, and on ChatGPT at "Ask for
risky" every command a task runs asks "Allow this Codex action?". A Skip is forgotten as soon as it's given, so the
task can ask again straight away. A card left for 2 minutes is a Skip. A press you allowed on a card goes to the
numbered control even if, while the card waited, the window changed under it (the app compares labels only for a
number from an older list).

**Change.**

- *Your turn.* Tasks get `needs_user({what, open?})`: what you need to do ("Sign in to GitHub") and the page or app
  that does it. The task waits (`waiting`, "Your turn" on its card) until you press **Done**, message it (saying
  "done" to Zen does), or Stop it. Zen shows the card and says it once, then shows it again (without saying it) after
  15, 30 and 45 minutes. After an hour it stops asking: the task hears that you didn't come back and ends saying
  what's left. **Open** opens a web page (http or https only, the card names its site) or an installed app, never a
  file or another scheme. The task prompt says when to call it: a sign-in, a verification code, a CAPTCHA, a payment
  or a system permission it can't give itself; never type a password or code it wasn't given, never pay.
- *Approvals per task.* Your answer on a task's card (Allow or Skip) counts for that task and that kind of action
  (moving to the Trash, sending messages, email, sudo, git push, one of your own phrases, or on ChatGPT a command)
  until the task ends; the card says so. Another task, the conversation and the task's next run (a follow-up after it
  finished) ask again. Paying asks every time it's allowed. A carried-on task still asks before every risky step (it
  may have done it already), and those answers don't stick. No answer in 2 minutes is a Skip that isn't remembered.
- *Checked again.* A press or a typing step you allowed goes ahead only if the numbered control still reads as it did
  on the card, and the window it was in is still there; otherwise nothing is pressed and the task is told to look
  again.

**Design.**

- `approvals.ts` (pure, tested): the kind of a card (`moveToTrash`, …, `custom:<phrase>`, `command`), what was
  answered per task and kind, and what's remembered (not for the conversation, payments allowed, a carried-on task,
  or a card nobody answered). `askUser` says whether a card was answered. Used by Claude's `checkTrust` and by
  `answerRequest` (Zen's tools and Codex's command approvals). Forgotten when the task's run ends (`task-board.ts`).
- Checking again: an allowed step is noted (`approvedSteps`, by task and the step's text) and the control call that
  carries it out sends `approved: true`. The app then compares the control's label now with the one listed and checks
  its window still exists, for any list, not only older ones.
- `your-turn.ts`: the wait (one per task), its reminders and the hour, `yourTurn` / `yourTurnEnded` events, and
  `yourTurnDone` from the app. A message to a waiting task answers the wait with your words. The board counts the
  wait like a card that's up, so the task is `waiting` and `list_tasks` says what for. A Stop ends the wait.
- The app: the "Your turn" card (Open and Done, said once), the island's task card (Your turn: what, with Open, Done
  and Stop), and `YourTurnDestination` (pure, tested): a web page or an app, or nothing.

**Tests.** Bun: approvals (both answers stick per task and kind; other tasks, kinds, the conversation and the next
run ask; payments, carried-on tasks and unanswered cards don't stick), on Claude (`checkTrust`) and ChatGPT
(`answerRequest`, a command approval); `needs_user` (the events, `waiting`, Done, a message, Stop, the hour with a short
clock, reminders); `approved: true` on an allowed control call only. Swift: the destination, the card and its
buttons, the island card; the label check after approval. Harness: `Scripts/your-turn-test.ts` (the brain with the
stand-ins: a task meets a sign-in page served on localhost, calls `needs_user`, the harness signs in and presses Done,
the task finishes with the page's secret; also Stop while waiting, and the hour with a short clock), on both engines.
Live: the same sign-in page with real Claude and ChatGPT.

**Done when.** A task that needs you says what for, opens the right page or app when you press Open, and carries on
when you press Done or say "done"; one answer on a task's card is the last for that kind of action in that task
(except payments and carried-on tasks); an allowed press never lands on a control that changed; the stand-in harness
passes on both engines and the live sign-in wall passes on ChatGPT and Claude.

**As built (5 December).**

- Approvals (`approvals.ts`): a card's kind is its risky action, `custom:<your phrase>` (as you wrote it), or, for what
  Codex asks to run, `command`. A task keeps its answers by kind until its run ends (`task-board.ts` forgets them when
  it finishes, settles or is stopped); the conversation keeps nothing. Not kept: an Allow to pay ("every time" on the
  card, while a Skip counts), anything while a task is carried on, and a card nobody answered (2 minutes). Calls of
  one kind made together share one card: the others wait for its answer. A skipped kind tells the task "already
  skipped… don't try it another way" (`SKIPPED_BEFORE`). Each answer is logged (`trust: Bash skipped: task t1 already
  skipped email`). The card says what its answer counts for ("Your answer counts for the rest of this task."). On
  ChatGPT at "Ask for risky", a plain command asks once per task; a risky one still asks for itself.
- Found and fixed on the way: on Claude, starting or messaging a task asked a card when its brief named something
  risky ("place order" in the brief of a task that would ask before paying anyway). The thread's task tools and
  `needs_user` never ask (`trust.ts`); ChatGPT's never did.
- Checked again: an allowed `press` or `type_into` is noted for a minute (`approvals.noteStep`), and the control call
  that carries it out goes to the app with `approved: true`. The app then checks the window it was in is still there
  and its label reads as it did on the card, for any list (`ControlLists.problem`): "[2] was "Send" when the user
  allowed it and now reads "Delete", so Zen didn't do it. Call ui_elements again."
- Your turn: `needs_user({what, open?})` on both engines (`needs-user.ts`: the SDK's `tool()` on Claude, a dynamic tool
  on ChatGPT), with a prompt section in each task's instructions. `your-turn.ts` keeps one wait per task: the
  `yourTurn` event (said once), again at 15, 30 and 45 minutes (`isReminder`, not said), and after 60 the task hears
  you didn't come back and ends saying what's left. Done (`yourTurnDone`), a message (its words are the answer, not a
  turn of their own), Stop, or the run ending ends it (`yourTurnEnded`, with why). The board counts the wait as a card
  that's up, so the task is `waiting` and `list_tasks` says what for; the conversation is told, so "I'm done" to Zen
  is passed on with `message_task`. Open: an http or https page (a bare site is https; no logins in the address) or an
  app by name; a file, a path or another scheme is refused with why, and the task asks again. The screen is let go
  while it waits.
- The app: a "Your turn" card (what it needs; Open, which keeps the card up, and Done; Done and Later without Open),
  said once, shown again with a tick; it goes when the wait ends however it ends, and on a brain restart. The island's
  task card says "Your turn", with what, Open, Done and Stop. "Done", "I'm done", "signed in", "I did it" said to Zen
  while one task waits answer it without the AI (`YourTurnSpeech`; "I'm done" used to end the conversation); with
  several waiting, the conversation works out which. `YourTurnDestination` reads the site from the address itself, so
  the card can't name one page and open another. The voice bar calls the tool "Waiting for you".
- Found on the live wall. Claude Code (2.1.337) moves an MCP call still running after 2 minutes, or one running when a
  message comes in, to a background task and tells the model to carry on: a task would have stopped waiting for you.
  Zen's server is marked `disableAutoBackground` (`screen.ts`; the SDK passes it on at the start, its types leave it
  out); Claude's stand-in logs it and `claude-tasks.test.ts` checks both sessions. Otherwise an SDK server's calls have
  no idle limit and 10⁸ ms (27 hours) in all. Codex kept a 5-minute wait too. And a ChatGPT task that had opened the
  sign-in page in Chrome itself asked without Open ("Sign in on the Chrome page I opened"): needs_user now asks for
  open every time, naming the browser when the task opened the page in one, since that's where you must sign in for it
  to see.
- Tests: brain 301 pass (`approvals.test.ts`, `your-turn.test.ts`, `claude-tasks.test.ts` with Claude's stand-in
  playing `#script` turns, and in `codex-tasks.test.ts` and `trust.test.ts`). Swift 677 pass (`YourTurnTests`: the
  destination, the card's words, spoken "done", the brain's card read; the island card; the label check after an
  Allow). `Scripts/your-turn-test.ts`: a sign-in wall on localhost; on each engine, with the stand-ins, a task meets
  it, Open shows the form, the script signs in and presses Done, and the task ends with the secret; "done" said to
  Zen; Stop while it waits; the hour on a short clock. 37 checks pass.
- Live (5 December, dev 1.0.19 (153), `bun Scripts/your-turn-test.ts live`): the wall on real ChatGPT (gpt-6.2-sol)
  and Claude (Opus 5.5). With each card left up 5 minutes first (`ZEN_LIVE_HOLD_MINUTES=5`), both tasks still waited,
  and after the sign-in and Done (said to Zen on ChatGPT, pressed on Claude) carried on to the secret; ChatGPT's card
  had no Open (the fix above). Without the hold, after it, every check passed on both: each task named Chrome for Open,
  having opened the form there, and Open brought it forward. One Claude run in between couldn't read the page after
  Done: the Mac sat at the lock screen (loginwindow in front) and this build has no Screen Recording grant, so it said
  so and stopped; the next run passed.

## 7. Zen's own typing: the cases left

Zen's typing already refuses a switched app and a locked Mac (1.0.17, `TypingTarget`). Added here: an app still
launching slowly, a Space switch, the target window closed, and a confirm card left open while the focus moves.
Unit tests extend `TypingTarget`'s, and the control harness gets one row for each.

**As built (5 December).**

- *An app still launching.* `open_application` waited at most 8 s for the app to come to the front, gave one that
  hadn't started yet (a first launch, which macOS may check first) a menu-bar app's second, and took one in front and
  done launching as ready without its window, so keys went to its menus. Now (`OpenedApp`) an app that wasn't running
  gets 30 s to start and, once in front, to show a window (`Front.hasWindow`: one at least 40 points across). "By
  another name" counts only another regular app coming to the front, so macOS's "Verifying…" or "downloaded from the
  internet" dialog isn't taken for it. Giving up says which: still behind another app, in front without a window, or
  not started ("macOS may be asking about it"). A wait of 3 s or more is told to the model ("It took 6 s to open.").
- *A Space switch.* One `FrontWatch` for the app notes when the Mac moves to another Space (a swipe presses no key or
  button). `TypingTarget.lost` now says why (`Lost`: switched, space or closed). A move since the conversation last
  looked or acted (other than in the 3 s after its own step: an app it opened comes up on its own Space) refuses keys
  and clicks unless the same window is in front again: "No keys were sent. The Mac moved to another Space (desktop)
  since you last looked: in front now is …". Typing under way stops too. A window `type_into` brings from another
  Space gets a second to arrive.
- *The window closed.* A window counts while it's on screen (`Front.isShown`: not closed, minimized, hidden, or on
  another Space). Keys and clicks are refused when the one it was working in has gone since it looked ("…is gone from
  the screen: closed, minimized or hidden, so keys would go to whatever is left"). Its own step can close it at any
  time after (Save, Send, ⌘W), so after one of those it counts only when you or another task did something too. A
  window that closes mid-typing hands the keys to the next one at once, so typing asks before every piece of text
  (cheaply, off the main thread); the rest is asked every 0.1 s as before. `Front.read` skips slivers and see-through
  windows when it picks the front one.
- *A card left open while the focus moves.* Return answers a confirm card only while nothing has come to the front
  since the card came up (`ReturnKey.answersCard(movedAt:)`: another app, or another Space, from `FrontWatch`). An app
  that comes forward by itself, or a swipe, presses nothing, but a Return then is for what's there. Each change is
  logged (`card: Return answers it` / `card: Return goes to the app in front`).
- Found on the way: the lock screen. Left alone in §6's live runs, the Mac had loginwindow in front while its lock flag
  said unlocked, and keys would have gone to its password field. `LockScreen.isInFront` (loginwindow or the screen
  saver in front) now counts as locked.
- *Found later (6 December): Zen's own key presses and clicks counted as yours.* `HandsOn` read when a key or button
  was last pressed from the HID system state, and the events Zen posts land there too. After 657 s idle, a → that Zen
  pressed in the test app read as 0.28 s ago. Its comment said they don't. Everything that read it erred on the safe
  side:
  - Return didn't answer a confirm card that came after Zen's own typing in the same request: the card took a click,
    or a "yes".
  - When Zen's own keys brought another app forward (⌘Tab, a launcher's Return), it was taken for your switch, and the
    next typing was refused until the model looked again: one step more.
  - A follow-up that started within 3 s of Zen's typing didn't take Return.

  The live harnesses were fooled too: `context-test.sh` took Zen's ⌘C for someone back at the Mac (§10). During a
  question it counts only the pointer. They read the system's count, which still holds Zen's keys.

  *Fixed (dev 1.0.19 (183)).* `HandsOnWatch` (`hands-on.swift`) is an event tap like the dictation key's: Accessibility,
  a thread of its own, and it never blocks or changes an event. It sees each key and mouse-button press go by, and
  whose it is. An event Zen posts carries Zen's process id (what `DictationKeyMonitor` already went by), so no marking
  was needed; the keyboard's and the mouse's carry none, and another app's its own. A listen-only tap would have
  needed Input Monitoring for keys.

  `HandsOn.lastAt` takes the system's count unless the last press in it was Zen's; then it takes your last one seen.
  A press the tap didn't see counts as yours while it's the last one, and a moment the tap was off counts as a press of
  yours. While secure input is on (a password field hides keys from taps), every press counts, Zen's too, as before,
  and so does every press until Accessibility is granted (Zen can't send keys then either). Left as it is: keys typed
  into a password field, then a key of Zen's after you've left the field. Those keys of yours aren't counted. Masking by time would have hidden a key you press while
  Zen types, the unsafe way; this doesn't. Times are kept on the uptime clock the system's count uses, so a clock
  change can't reorder them.

  Tests: Swift 802 pass (`HandsOnTests`: Zen's press left out, yours after it, a press the tap didn't see, hidden keys,
  not watching yet, and whose a real event is by its process id). `Scripts/hands-on-test.sh` on 183: Zen's → and " ok"
  left yours at 1072 s ago while Zen's and the system's count read 0.16 s; the script's own → (another process, as
  yours would be) counted at once; with a card up, Return still answered it after Zen's →, and went to the app in front
  after the script's. `typing-test.sh`: every row passes. Idle CPU 0.3 %.
- Tests: Swift 686 pass (`TypingTargetTests`: Space moves, closed windows, its own steps; `OpenedAppTests`: first
  launches, no window, not started, by another name; the lock screen; `ReturnKeyTests`; `ControlListsTests` drive the
  control with a pretend Mac: refused after a Space move or a closed window, typing stopped by either, a window its own
  step closed). `Scripts/typing-test.sh` (live, with the dictation test's app as "Zen Typing Test" and "Zen Slow
  Start", which takes 3 s to launch and 3 s more for its windows; a dev hook `confirm` shows a test card). On dev
  1.0.19 (155) all seven rows pass, three runs: a closed window gets nothing; one its own ⌘W closed hands the keys on;
  after a move to another Space nothing is typed; typing under way stopped after about 1,640 of 10,292 characters
  when the Mac moved (none reached the other window), and when its window closed (16 to 32 characters, a piece or two,
  reached the next window; about 150 did on the first build, which asked only every 0.1 s); the slow app was waited
  for ("It took 6 s to open.") and what was typed next landed in it; Return answered a test card for a second and
  more, until another app came forward, then didn't. No regressions: the click test 16/16, `dictation-test.sh` 8/8
  (it shares the test app, which gained ⌘W, full screen and the two delays), `task-test.sh all` on 155.

## 8. Failures that explain themselves; Report a problem

- One plain line and one button for each: microphone permission, a silent mic, a speech model missing or
  downloading, a full disk, an engine not installed or signed out, a plan limit with its reset time, a provider
  outage, no internet, Accessibility or Screen Recording missing, and a safety refusal.
- Each gets a dev hook that forces it (`forceProblem name`), so `Scripts/problems-test.sh` shows every card and the
  click test presses every button.
- **Report a problem:** writes a file with versions, timings and recent errors, shows it to you, and opens a
  Mail draft with it attached. No audio, screenshots or transcripts unless you tick them, and no upload service.

**As built (5 December).**

- *One card for each failure.* `Problem` ([problem.swift](../../src/swift/app/problem.swift)) is every failure Zen can
  explain: its label, its one plain line, its buttons (`Problem.Fix`), its colour. 13 kinds, 22 variants: the
  microphone, Accessibility and Screen Recording, each when a step needs it, when it was turned off, and (the first
  two) at launch; a silent mic, or one turned down; the speech model downloading, short of disk, or failed; a full
  disk; an engine not installed, signed out, at its plan limit (with the reset time when the engine gives one, and
  "Use ChatGPT" only when the other engine is there), or having an outage; no internet (requests queued); the engine
  unreachable; a safety refusal. The cards Zen had (mic, models, offline, limit, sign-in) are built from it now, so
  each is worded once. Every card is logged (`problem: limit · Claude limit reached · Resets 2:30pm [Use ChatGPT,
  Wait]`), and so is every button pressed (`problem: limit → Use ChatGPT`).
- *Read from what the engine says.* `EngineProblem.read` tells, in this order: a refusal ("usage policy", "unable to
  respond to this request", a content filter: "It says that goes against its usage policy. I can explain the idea
  instead."), a limit (the reset time from "resets 2:30pm", "try again in 3 hours" or "wait until Monday 9am", only
  with a number in it), a sign-out, an outage (overloaded, 5xx, server errors: "…so it isn't your plan or your Mac.
  Try again in a minute.") and a request that didn't get through (refused, reset, DNS, timed out: "Check your Wi-Fi,
  VPN or firewall"). Claude Code words some errors as a reply ("API Error: 529 …"); those count as errors
  (`isErrorReply`). An error none of these explain still says "Didn't work out", now with a Report button.
- *The buttons.* Turn on asks for the permission or opens its pane; Choose mic, Sound Settings, Try again (talk
  again); Free up space opens Storage settings; Install and Sign in run the command in Terminal, then send the request
  again once it's done (unless you've asked something since); Use ChatGPT finishes the request there; Send again;
  Explain instead asks for "the general idea behind it, in plain words"; Cancel drops what's queued.
- *Found on the way, with no card before.* An engine not installed was a plain error from the brain's start; the
  bridge now says which (`.engineMissing`), with Install and Use the other. It found out inside `say`, before the app
  had set up what waits for the answer, so whatever it showed was undone at once: on screen, "thinking" for good; out
  of sight, "On it" in its place. It's told on the next turn of the main loop now (`BrainBridge.tell`, once for
  requests sent together), and so is the brain missing from the app. A full disk said nothing until speech
  broke (1.0.17's "laptop mic not working"); `DiskWarning` checks at launch and every 15 s at rest, says so under 1 GB
  free, again after 4 hours or once it halves, and is quiet again over 1.5 GB. A click, keys or a screenshot refused for
  want of Accessibility or Screen Recording told only the model; the step's result now names the permission
  (`ControlResult.needs`) and you get its card, at most once in 2 minutes.
- *Report a problem*, in the menu ("Report a Problem…") and on a failure Zen can't explain ("Report"). The window shows
  the whole report before anything goes: versions (Zen, macOS, the Mac, Claude Code, Codex), free disk, engines and
  sign-in, the voice models, permissions, settings, the median and 90th-percentile timings per engine with the last 20
  turns, the recent errors, and the last 150 lines of the log from the last 48 hours. Email Report… opens a draft in
  your own Mail to hello@pixelzen.app with it attached (without Mail: an email to fill in, and the file in Finder).
  It's kept in `~/.pixelzen/reports` (0600, in a 0700 folder). The log goes through an allowlist of line kinds
  (`ProblemReport.kept`): a kind nobody checked stays out. What you said and Zen's replies go only if you tick them,
  a screenshot (the main display, without the report window) only if you tick it, no audio (Zen keeps none), and
  there's no upload service. Unticked, the plain lines lose task names, what a card read out, and a control step's
  reason past its first sentence and anything quoted. Your home folder is "~" and email addresses are "…@…".
- Tests: Swift 711 pass (28 new: `EngineFailureTests` for outages, dropped connections, refusals, reset times and
  errors worded as replies; `ProblemCardTests` for every card's wording, buttons and log line; `DiskWarningTests`;
  `ProblemReportTests` with a fixture log full of secrets; `BrainStartFailureTests`: told after `say`, once).
  `Scripts/problems-test.sh` on dev 1.0.19 (158): all 22 cards, each of their buttons pressed in rehearsal (logged,
  not run); down the real path, an outage, a dropped connection, a refusal, a limit with its reset time, a sign-out,
  an error worded as a reply (an outage) and one Zen can't explain (no card); a request on screen and one out of
  sight with the engine's tool missing (dev hook `engineMissing`): the card, which stays, and Zen free; the disk card
  from the real check; the Screen Recording card from a real screenshot (the dev build lacks it); the report private,
  with none of your words, ~ for home, and the right versions. The click test on every card's every button, 36/36
  with the Mac left alone (a run while it was in use lost 3 clicks, and said so). No regressions: the click test's
  other 16/16 and `idle-test.sh` (idle 0.30 %, a card 0.55 %) on 156, `task-test.sh all` on 156 and 158.

## 9. Hearing you on every setup

A dead mic switches to another and says so. USB interfaces, including unusual sample formats. Echo cancelling checked
on MacBook Pro speakers, external speakers and display speakers. A keyword-spotter trial for "Hey Zen" while media
plays ([WAKE-PLAN.md](WAKE-PLAN.md)), with honest Settings text until it works. Tested with the existing harnesses
(`mic-test.sh`, `route-test.sh`, `echo-test.sh`, `wake-test.sh`, `duck-test.sh`) on two Mac models.

**As built, part 1 (5 December): a dead mic, USB rates, the Settings text.** The keyword-spotter trial is part 2,
below.

- *A dead mic gives way.* A mic that sends only digital silence (every sample since it opened below -120 dBFS: muted
  on the mic, a virtual input with nothing routed to it) or nothing at all is left out for half an hour, as if
  unplugged (`DeadMics` in [capture-plan.swift](../../src/swift/audio/capture-plan.swift)), and capture moves to the
  next mic that could hear you: the default input or the built-in, never a loopback (Teams Audio, BlackHole) and never
  a closed MacBook's own mic (`CapturePlan.fallback`). A talk moves about 2.5 s in and goes on ("audio: Microsoft
  Teams Audio sent only silence; listening with MacBook Air Microphone instead"); the bar says "Listening with
  MacBook Air Microphone", and under it "Microsoft Teams Audio sends no sound, so I'm listening with MacBook Air
  Microphone. Go ahead." A mic that couldn't be opened or sent no audio moves the same way. With no other mic, the
  card says what's wrong, as before. A turned-down mic (Sound → Input at 0) keeps its card with Sound Settings:
  another mic would hide the setting. Picking a mic in Settings forgets what was found.
- *"Hey Zen" stays on the mic you picked.* Muted, it may be muted on purpose, and "Hey Zen" isn't something you just
  asked for: it pauses ("Paused: your chosen mic sends no sound") and tries again in a minute. It never opens another
  mic, even after a talk found the picked one silent and moved off it (`wakeAvoids`). With "System default" picked
  it moves on, as a talk does.
- *USB rates.* Above 96 kHz the default converter to 16 kHz lost level: 1.6 dB at 176.4 kHz, 2.3 dB at 192 kHz, 7 dB
  at 384 kHz. Minimum phase at its best quality keeps every rate from 8 to 384 kHz within 0.04 dB, holding nothing
  back, for about 2 ms of work per second of sound (`PCMResampler`); up to 96 kHz nothing changed. At 176.4 and
  192 kHz it holds back up to 20 ms at a time, which comes out with the next blocks (it doesn't grow over 20 s).
- *The Settings text.* Under "Hey Zen": it doesn't hear you over a video or music playing on this Mac yet, so hold
  the talk key then; the mic stays on while Zen waits (macOS shows the orange dot), and what it hears stays in memory
  on this Mac.
- *Found on the way: the brain outlived its app.* The idle test read the brain at 100 % CPU: two brains from quits
  half an hour before were still running, a core each, and one from 17:26 had crashed after 77 minutes. When the
  app quit, a line the brain wrote after it had gone failed (EPIPE); with no handler on stdout the failure came back
  as an uncaught error, whose log line failed too, round and round without a pause, so the brain never reached its
  exit, nor gave Codex's server back. The brain now stops writing once its output fails and closes
  ([protocol.ts](../../src/typescript/protocol.ts) `onAppGone`); it closes when launchd takes it over (the app
  crashed or was killed, even while the brain was starting); and it exits within 5 s of closing, whatever a step
  does. `app-gone.test.ts` runs the brain both ways (both fail without the fix), and the compiled brain, made to
  write after its reader had gone, left at once instead of spinning.
- *Not yet.* Echo cancelling on external and display speakers, a USB interface and a second Mac model need that
  hardware: rows in [TESTING.md](TESTING.md) §3.
- Tests: Swift 717 pass (new: a dead mic left out as if unplugged, the next that could hear, never a loopback or a
  closed MacBook's mic, forgotten after half an hour or a pick, "Hey Zen" leaving it out too; every mic rate from 8 to
  384 kHz at full level; the pause's wording). `Scripts/dead-mic-test.sh` (new) on dev 1.0.19 (162), with Microsoft
  Teams Audio standing in: the talk moved 2.6 s in and went on, the bar said so, no card; the next talk went straight
  to the MacBook's mic; "Hey Zen" paused on the picked mic; a new pick tried it again; settings back. No regressions:
  `mic-test.sh` builtin, default and `--session` heard the sentence; `idle-test.sh` (app 0.17 %, a card 0.30 %, over a
  task 0.45 %); on 163, `task-test.sh all` 469/469, the click test 52/52 and `problems-test.sh`.

**As built, part 2 (5 December): the keyword-spotter trial.** Not adopted; the numbers are in
[WAKE-PLAN.md](WAKE-PLAN.md).

- *The trial.* FluidAudio's `CtcKeywordSpotter` with Parakeet CTC 110M, against Parakeet and Zen's rules, on the same
  264 clips: calls alone and over a news recording at +12, +6 and 0 dB, phrases that mustn't wake Zen, and the news
  alone. The small model doesn't hear "Zen" (it writes "Heen", "H in", "C on"), so its scores don't tell a call from
  other speech. Parakeet's rules did better at every level: 5/16 calls at +12 dB, where the spotter caught none at any
  threshold that kept false wakes down. Over a video, hold the talk key, as Settings says.
- *The dev aid.* `PixelZen --spot <wav>…` (local builds) prints a line per file: what Parakeet writes, whether Zen
  would wake on it, and the spotter's best score for each phrase, where it found it and what that cost (about 15 ms
  per second of audio on the GPU). Options:
  - `ZEN_SPOT_TERMS` takes exact token ids.
  - `ZEN_SPOT_DECODE=1` adds what the small model writes.
  - `ZEN_SPOT_NO_PARAKEET=1` leaves Parakeet out.
  - `ZEN_SPOT_UNITS` moves both models off the GPU, where they run by default (`ParakeetEngine.testComputeUnits`, dev
    builds only). Run from a terminal on the Neural Engine, Parakeet first needed a compile that ran over 5 minutes at
    2.3 GB of memory and took free disk from 1 GB to 230 MB before it was stopped.
- *Found on the way.* The dev aids that ended in `dispatchMain()` (`--transcribe`, `--say` and the new `--spot`)
  could hang for good: Parakeet's status, watched on `OperationQueue.main`, waited for a main queue that a worker
  thread was running. They now keep the main thread's run loop going (`serveMainUntilExit` in
  [main.swift](../../src/swift/app/main.swift)). A new build's first launch takes about 50 s to get Parakeet ready
  (49 s on 163), while macOS compiles it for the Neural Engine and the island says "Getting my better ears · 99%":
  that's for §11.
- Tests: the build (dev 1.0.19 (169)); `--spot` on all 264 clips, again with the spotter alone and the phrase in
  capitals, and on the CPU. Nothing Zen does for you changed (Parakeet loads exactly as before), so the Swift suite
  and the live harnesses weren't rerun for this step.

## 10. The context pack

On each turn, exact text about what's in front: the app, the window title, the focused field and its text (never a
password field), the selection, the document's path, the browser's address and title, and the visible controls
([ui-elements.swift](../../src/swift/control/ui-elements.swift)). A screenshot only when the request needs pixels or
the engine asks. Measured before and after: answer latency (`latency-report.sh`) and image tokens per turn.

**As built (6 December).** A spoken request carries one note on what was in front as you started talking, read as
text through Accessibility ([context-pack.swift](../../src/swift/control/context-pack.swift)):

```
[On screen when the user spoke (read by Zen as text; the user didn't say this):
App: Google Chrome
Window: "Inbox (3) - Gmail"
Address: https://mail.google.com/mail/u/0/#inbox
Cursor in: text area "Message Body", holding "Hi Anna, thanks for the notes"
Selected: "the quarterly numbers"]
```

- *What it holds.* The app, the window's title, the file the window shows (`AXDocument`, `~` for home), a browser's
  address (the page's own, else the address bar's, from a short search that never goes into the page), the field
  with the cursor and its text (up to 1,200 characters, cut around the cursor), and the selected text (up to 2,000).
  It's one paragraph (no blank line, even when what it quotes has some), ahead of any attached files and your words,
  so the Threads window shows it as a note ("On screen: Google Chrome · Inbox (3) - Gmail"), and thread titles and
  recaps leave it out.
- *What it never holds.* Nothing at all with Mac control off or the Mac locked. A password field only says it's there
  ("Cursor in: a password field (not read)"). A password manager (1Password, Bitwarden, LastPass, Dashlane, Enpass,
  Apple's Passwords, Keychain Access) gives only its name. In an address, what a sign-in token, a code, a key or a
  session is set to is left out (`token=…`). The log says what was found, never what it says ("context: Mail · window · text area
  15 chars · selection 21 chars (3 ms, request 7)"), and only for a request that carried it: a listen in which
  nothing is said leaves no trace.
- *When it's read.* As a listen for Zen begins, off the main thread, in a few milliseconds (each question to the app
  times out at 0.2 s; a browser's search stops at 0.4 s). Each listen keeps its own, and it travels with what was
  said: in a request sent early at a pause, in quick commands and small talk that fall back to the engine, and in
  "Hey Zen, …" said in one breath, which reads it then and waits for it 150 ms at most. Words added to a request
  that's running, a typed request and a request sent again later carry none. Reading switches nothing on in the app
  (listing a window's controls does: VS Code takes that for a screen reader), and the note doesn't list the controls:
  that stays a tool (`ui_elements`) for when the engine needs it, not thousands of tokens on every turn.
- *What the engines are told.* With Mac control on, both engines' instructions say what the note is: not something
  you said, nothing to read back; where "this", "here", "this page" and "what I selected" point; `read_text` or
  `ui_elements` for more; a screenshot only for what text can't tell (a photo, a chart, a video, a layout), or when
  nothing else is enough ([constants.ts](../../src/typescript/constants.ts) `SCREEN_NOTE_PROMPT`). The quick lane
  looks past the note, so chat stays quick.
- *Measured.* A turn's line now ends with the note's size and the engine's steps and screenshots ("… total 3.10 ·
  note 412 · steps 1 · screenshots 0"; a `computer_batch` ending in a screenshot isn't counted), and
  `latency-report.sh` sets spoken turns with the note against those without. `Scripts/context-test.sh` (new) brings
  a test app in front and checks each read: the title, the file, a field's text, the cut around the cursor, the
  selection, a text field, a field in another window, a password field, a labelled view, a password manager's name
  only, and every read under 150 ms. `--browsers` reads the browsers you have open, as they are. `--live` asks six
  questions about the test app, each with the note and without it (a dev switch, `screenNote`), each in a new
  conversation, in silent mode: right answers, latency, steps and screenshots side by side.
- *Settings.* Mac control's line says it now: "Reading what's in front as you talk, seeing your screen, clicking and
  typing."
- *Run on 6 December (dev 1.0.19, 181 and 182).* `context-test.sh --browsers --live`: every read right (11/11, the
  slowest 8 ms), Chrome's address read. The live turns on ChatGPT ran in two goes. The first stopped after 5 of the
  12, and not because someone came back, as it said: Zen's own ⌘C had reset the HID idle time. Its clean-up put silent
  mode back before the question under way was answered, and that answer was said aloud. `--live 6 --from 3` ran the
  rest on 182. In all, with the note: 7 of 7 right ("The window is called “Trip notes – Lisbon.”", "“rememeber” should
  be spelled “remember.”", "The window is showing Lisbon trip dot txt."), 4.0 to 5.6 s, no steps. Without it: 4 of 6
  right, 5.7 to 11.8 s, 1 to 6 steps. It named the window's title for "Which file is this window showing?" and said
  "I'll check your itinerary…" for "What time do my flights land?". That one took "my flights" for the user's own and
  started a task, "Flight arrival times", which searched their Gmail and Calendar for 15 steps. Its answer was said
  aloud at 08:22, after the run had put silent mode back. The questions now say "here", as the others do ("What time do
  the flights here land?"). Any task a question starts is stopped at once and counts against the answer, and there is
  no live run while a task runs. To count the selected words it pressed ⌘C, read
  the clipboard and wrote back what read_clipboard had first said, "The clipboard has no text.", over what had been
  there. That is fixed: see the next point. Before a release has the note, the privacy policy
  ([pages.py](../../site/scripts/pages.py), "Zen sends your request (the text of what you said or typed, and any files
  you attach or screenshots it takes…)") must say it sends this too.
- *What the clipboard held comes back.* Before a ⌘C or ⌘X that Zen presses, or a `write_clipboard`, Zen keeps what
  the clipboard holds, every format of it (`ClipboardKeep`, kept the way dictation's paste keeps it). Written back
  afterwards, read_clipboard's own words for a clipboard with no text (or nothing at all) put that back instead of
  being written, unless someone has copied something since. Two exceptions:
  - A password manager's secret isn't kept: put back, it wouldn't be cleared in time, so the clipboard is cleared
    instead.
  - Nothing is kept more than 5 minutes.

  After ⌘C, Zen waits up to half a second for the app to copy, so a read_clipboard straight after reads the copy.
  `Scripts/clipboard-test.sh` checks it live through the dev hook `control` (no AI used): an image comes back, a newer
  copy is left alone, and text written back is written. All passed on 182. In a live turn without the note, ChatGPT's
  write-back got "Put back what the clipboard held before." `context-test.sh` changed too:
  - A stop now stops the question under way (Esc) before silent mode goes back.
  - After the live turns, the clipboard is put back.
  - During a question, only the pointer counts as someone at the Mac.

  Swift 795 pass, 10 of them new.
- Tests: Swift 736 pass, and the related suites again after the last changes (new: the note in every form, a
  password field never read, the log without words, one paragraph whatever it quotes, the cut around the cursor,
  secrets kept out of addresses, paths, field kinds, password managers, the message's order, the Threads line, steps
  and screenshots); the brain 266 (new: the quick lane past the note, titles and recaps without it, the instructions
  with Mac control on and off). Built as dev 1.0.19 (172).

## 11. Small things

What's new card after an update (from the bundled changelog, once); voice speed 0.75× to 1.5× (Settings → Voice);
settings by voice through [quick commands](../../src/swift/app/quick-commands.swift) with no AI ("talk slower", "turn
on Hey Zen", "be quiet for an hour", "use ChatGPT"); answer style kept in shared memory; a muted Mac keeps the reply on
screen with Copy and Turn sound up; quiet on real calls and while sharing the screen. Each has unit tests (quick
commands are pure) and a TESTING.md line.

**Built ahead of the rest (5 December): a card that waits costs next to nothing.** A "Task done" or "Task cut off"
card kept the voice bar redrawing for as long as it was up, 8 to 13 % of the CPU (found during §5). Two causes: Zen's
face breathes on the card, and the resting pill, which steps aside by going transparent (alpha 0), kept its own Zen
and working dots drawing behind the bar while a task ran, since to macOS it was still visible. Now Zen's face on a
card that waits is lively for the card's first 10 s (about as long as saying it takes), then rests
(`ZenFace.waitingCard`; a new card wakes it), and `readsOnScreen` counts a see-through window as off screen
(`OnScreen.isSeen`, watching the window's alpha). Tests: `waiting-card-tests.swift`, and `Scripts/idle-test.sh` (idle;
a silent waiting card; the same card over a pretend running task). On 1.0.19 (152): 0.33 %, 0.50 % and 0.55 % of the
CPU with nothing redrawn (151: 8.45 % and 9.25 %); Zen still breathes for a card's first seconds, the pill still
animates beside a running task, and again once a card over it has gone; click test 16/16.

**As built, part 1 (6 December): no "99%" card at launch.** At every launch Parakeet reported its files present
(FluidAudio's progress at 1.0, held at 99 %), so the island said "Getting my better ears · 99%" while the model only
got ready: a few seconds, 26–49 s the first time after a new build while macOS compiles it for the Neural Engine.
Now a model that's all here is getting ready (`VoiceModels.State.preparing`, from 99 % on; Settings and setup say
GETTING READY instead of a full bar), and a model already on this Mac gets no card at launch
(`Problem.speechModel(state:isDownloaded:isShown:)`). A real download keeps its card and percentage; once the files
are all here the card says "Getting my better ears ready" ("Parakeet is on this Mac and starting up: up to a minute
after an update."), then "Better ears ready". Tests: Swift (no card for a model already here; the card for a
download, its end and a failure; progress never going back, and getting ready from 99 % on), the affected suites 46/46;
on dev 1.0.19 (173) the first launch got Parakeet ready in 26 s with no card (172: "problem: speech-model · Getting my
better ears · 99%").

**As built, part 2 (6 December): voice speed.** One speed for both voices, 0.75× to 1.5×: Settings → Voice → Speed is
a slider in 0.05 steps (it was three choices, 0.9× / 1× / 1.2×, for Kokoro only; the macOS voice had none). It's kept
as `textToSpeech.speed`; a speed chosen before (`textToSpeech.kokoro.speed`) moves there (`ConfigMigration.voiceSpeed`),
and a hand-edited one comes back inside the range on load. Two things made the speeds honest, both measured with the
`--say` dev aid (now `--say "<text>" <out.wav> [speed] [macos]`, printing how long the speech itself lasts):

- The macOS voice's rate isn't its speed: it moves in steps (on macOS 26, Samantha, Daniel and Moira alike, 0.31 to
  0.36 all sound 0.77×, 0.53 1.1×, 0.60 1.48×), so each speed takes the nearest step heard
  (`SystemTextToSpeech.heardSpeeds`); 1× keeps 0.52, as always.
- Kokoro barely changed between 1× and 1.3× and then jumped (1.25 sounded 1.15×, 1.3 1.17×, 1.4 1.44×): FluidAudio
  rounds each sound's length to whole 25 ms frames on its own, and most last 1 to 4. PixelZen's patch to FluidAudio
  (`Scripts/patches/fluidaudio-kokoro-speed.patch`, applied by `fetch-deps.sh` after each fetch; a patch that no
  longer applies stops the build) carries the remainder from one sound to the next at speeds other than 1×, each sound
  within a frame of its own length. Now 0.75 sounds 0.73–0.76×, 1.25 1.22–1.27×, 1.5 1.43–1.49× over three sentences;
  at 1× the audio is byte for byte what it was.

Zen's commonest short lines ("Done.", "On it.") are said again a second after the speed or the voice changes, so they
still play at once. Tests: Swift (`voice-speed-tests.swift`: the move, the range, the dev hook, the labels, the slider's
steps, the macOS voice's steps, and Kokoro's rounding: the whole scales with the speed, each sound within a frame, 1×
untouched); `Scripts/voice-speed-test.sh` on dev 1.0.19 (175): Kokoro 0.72× / 1.22× / 1.44×, the macOS voice 0.77× /
1.26× / 1.48×.

**As built, part 3 (6 December): settings by voice.** Zen's own settings change the moment they're said, with no AI
([`SettingCommand`](../../src/swift/app/setting-commands.swift), heard just before the quick commands, and like them
only as the whole sentence):

- Pace: "talk slower", "speak a little faster", "slow down", "speed up", "you're talking too fast", "talk normally",
  "normal speed". A step at a time through 0.75×, 0.85×, 1×, 1.15×, 1.3× and 1.5× (from a speed set in Settings
  between two steps, the next one), and the answer comes at the new pace: "Okay, slower.", or "This is as slow as I
  go." Straight after, "slower", "even slower", "a bit faster" and "too fast" alone count too, unless Zen has just
  asked something. Said over a reply, the rest of the reply goes on at the new pace.
- Hey Zen: "turn on Hey Zen", "turn hey zen off", "stop listening for Hey Zen" (also as Parakeet often hears it,
  "Hey Zan"). Turning it on this way counts as its offer taken, so no "New · Hey Zen" card follows.
- Silent mode: "be quiet for an hour", "stay quiet for 30 minutes", "don't talk for the next hour", "go silent for an
  hour and a half". Zen goes silent with an end time: "Quiet until 3:40 PM." on the island, and in Settings beside the
  switch. The time is kept in the config (`silentModeUntil`) and silent mode ends by the clock, also asleep or after a
  relaunch. "Go silent" or "turn on silent mode" lasts until it's turned off; "you can talk again" or "turn off silent
  mode" ends either early. Switching silent mode by hand drops the time. Times can be digits or words, "half an hour",
  "an hour and a half", "a couple of hours", or "a while" (an hour), up to 12 hours.
- Pause: "pause for 15 minutes", "take a break for half an hour", "stop listening for 10 minutes": the menu's Pause.

What other parts of Zen hear first stays theirs: "be quiet", "stop talking" and "quiet" alone still stop Zen at once,
"use ChatGPT" still switches engines, and "pause the music", "slow down the video" and "turn off the wifi for an hour"
aren't settings. The change goes through Settings (`Controller.onChangeConfig`), so the window, config.json and the
controller all have it before the answer is spoken, and the AI gets a note of it, as with quick commands. Tests: Swift
(`setting-commands-tests.swift`: what's heard as each, what's left alone, lengths of time, the steps and replies, the
end time kept in the config, the log's names), 773 in all; `Scripts/settings-voice-test.sh`, which says each line to
the running app through a dev hook and checks the log, config.json and the island, all in silent mode. On dev 1.0.19
(176): 17/17, the pace steps, Hey Zen on and off (the mic open 0.6 s between), the 10 minutes dropped by the switch,
and "be quiet for 1 minute" and "pause for 1 minute" over after 60 s and 59 s, with the talk key refused meanwhile;
`Scripts/voice-speed-test.sh` as before (Kokoro 0.72× / 1.22× / 1.44×, the macOS voice 0.77× / 1.26× / 1.48×).

**As built, part 4 (6 December): a muted Mac.** On a muted Mac, or one turned all the way down, a reply was said to
nobody and gone. Now Zen checks first ([`SoundOutput`](../../src/swift/audio/sound-output.swift): the default
output's mute and volume from Core Audio, the whole output's or else its channels'; an output that can't tell, as HDMI
often can't, counts as heard). The reply stays on screen, eight seconds longer than reading it takes, with "Your Mac
is muted", Copy and Turn sound up. Turn sound up unmutes the output, brings a volume at zero up to half (one turned
down but not off stays as it is), then says the reply; an output Zen can't change opens Sound settings instead. It
covers the reply to what you asked (nor is anything said as the reply is written: it comes whole), a reply that
waited out of sight, and Zen's own answers (quick commands, settings by voice, small talk). Silent mode shows replies
as before. Headphones that aren't muted are heard, whatever the speakers are set to. Tests: Swift
(`muted-mac-tests.swift`: what counts as muted, Zen's own answers, reading this Mac's sound), 776 in all;
`Scripts/muted-test.sh`, which fakes a muted Mac with the dev hook `fakeMuted` (the real sound untouched) and sends
a reply down the real path with `engineResult` (no AI used): on dev 1.0.19 (177) a reply that waited and "what time
is it" both stayed on screen with Copy and Turn sound up, and nothing was said.

**As built, part 5 (6 December): What's new.** After an update Zen shows a card once, at rest and when no
permission card is waiting (as the "Hey Zen" offer does, and before it): "New in 1.1.0", the release's title and
the first sentence of its first change, up to a colon (the whole of it was cut off mid-word on the card), with See
what's new (the site's changelog at that version, pixelzen.app/changelog/#v1-1-0) and OK. It comes from the
changelog the app carries ([`WhatsNew`](../../src/swift/app/whats-new.swift); build.sh copies site/changelog.json in,
and warns when a release build's version has no entry), and the version it was shown for is kept
(`lastSeenVersion`), so it never comes twice. A new install only notes its version; a copy set up before this came
along counts as updated; a version with no entry (a dev build) shows nothing; going back a version shows nothing. The
updater's "Zen updated" notice now comes only when there's no such card. Tests: Swift (`whats-new-tests.swift`: the
entry for a version, the card's line, when it's due, versions by number, the version kept in the config, and every
entry of site/changelog.json readable), 782 in all; `Scripts/whats-new-test.sh`. On dev 1.0.19 (178, 179): the first
launch logged "whats new: noted 1.0.19 (no entry for it)" 9 s in and kept 1.0.19, the next showed nothing; the dev
hook's card for 1.0.18, "New in 1.0.18 · A soft “Hey Zen” is enough", went with OK and left 1.0.19 kept; a version
with no entry showed nothing (5/5).

**As built, part 6 (6 December): answer style.** "Shorter answers", "the yes or no first", "simpler words", "answer
me in French": said once, it holds for every answer after, on either engine. Both have a tool for it, `answer_style`
([memory.ts](../../src/typescript/memory.ts); Claude's is loaded up front, so it doesn't look it up first or write a
memory file of its own instead), which keeps the style whole (what still holds, with the change) as the memory
"Answer style" (answer-style.md, type feedback): Settings → Memory lists it, and Forget there drops it. Other memories
are read when they're relevant; this one goes whole into the instructions of every conversation and task, Claude's
and ChatGPT's alike, ahead of the rules on length and wording it changes (never the safety rules), cut at 1,000
characters. Asked for during a conversation, it's followed from that answer on, and the instructions carry it from the
next conversation. "Answer the usual way again" saves it empty, and the memory goes to the Trash; "say that more
simply" is for that answer alone. ChatGPT threads started before this have older tools and are replaced once by new
ones (carrying how they ended), as with any new tool. Tests: TypeScript (`memory.test.ts`: one memory, replaced whole,
empty goes back, ChatGPT's remember under that name is the same memory, another memory's file left alone, a file
written by hand, the instructions with and without a style, a long one cut; `session.test.ts`: Claude's thread and
task get it and have the tool; `codex-tasks.test.ts`: ChatGPT's thread and task the same), 276 in all;
`Scripts/answer-style-test.sh`, live with the AI in silent mode (your memory, engine and silent mode put back after).
On dev 1.0.19 (179): ChatGPT saved "Answer the user in French from now on…" with `answer_style` in 6.3 s and no other
memory; a new ChatGPT conversation answered "Is the Pacific Ocean bigger than the Atlantic?" with "Oui, l'océan
Pacifique est…", a new Claude one "Is a tomato a fruit?" with "Oui, botaniquement c'est un fruit…"; Claude's
`mcp__zen__answer_style` took it back in 2.2 s (7/7).

**As built, part 7 (6 December): quiet on real calls.** On a call, what Zen says on its own went into the call too: a
task done, one cut off or waiting for you, a reply that waited out of sight, the pet's progress. Now each is shown
instead, with no chime ([`QuietTime`](../../src/swift/app/quiet-time.swift)): a reply that waited stays on screen with
"You're on a call", Say it and Copy; a task's card comes as usual, unsaid. What you ask Zen is answered out loud as
always. A call is another app with the mic open, from Core Audio's list of its clients (`RecordingApps.call`, from
the same list "Hey Zen" pauses for), unless it's an app that records: GarageBand, Logic, QuickTime, Voice Memos, Photo
Booth, OBS, Audacity, Audio Hijack, Loom, ScreenFlow, Camtasia and the like (`RecordingApps.recorders`). FaceTime only
open has no mic open, so it isn't one. Sharing the screen in a call is covered by the call, and a mirrored display
(presenting to a room or a TV) counts too ("Your screen is mirrored"). Not covered: a screen shared with no mic open
anywhere, since macOS tells no app that another is capturing the screen (only a private call would). It's asked only
when Zen is about to speak up, so it costs nothing in between. Tests: Swift (`quiet-time-tests.swift`: real calls
only, the words, the dev hook), 785 in all; `Scripts/calls-test.sh`, which fakes a call with the dev hook `fakeCall`
and sends a reply that waited and a task's result through `engineResult` (which now takes a task's `job`). On dev
1.0.19 (181): on a pretend call in zoom.us, the reply and the task's card stayed on screen, unsaid; mirrored, the same;
the real check here found no call; `Scripts/muted-test.sh` passed as before.

**The rows out loud (6 December, dev 1.0.19 (182)).** Left out at night, the `--aloud` rows of parts 3, 4 and 7 ran
in the morning, and every one passed:
- `settings-voice-test.sh --aloud`: "You can talk again" was answered out loud.
- `muted-test.sh --aloud`: Turn sound up said the reply.
- `calls-test.sh --aloud`: Say it said the reply on a call, "what time is it" on a call was answered out loud, and with
  no call a reply that waited was said.

Each put the settings back as they were.

## 12. The camera-island MacBook Pro

**The Mac.** The MacBook Pro with the PROLED XDR display (October 2026) has no notch. Its camera sits in a small black
capsule cut into the screen a few points under the top edge, with lit screen all round it, and macOS 27 draws its own
Dynamic Island around that capsule (Spotlight, Live Activities, Siri) in a window above every app's. It comes as the
14-inch (Mac17,11 and Mac17,13, 3,024 × 1,986 pixels) and the 16-inch (Mac17,10 and Mac17,12, 3,472 × 2,266), both
254 pixels an inch, and its screen takes touch. We don't have one. The sizes below were measured by the makers of
Droppy, another notch app, on the 16-inch at its default 1,736-point width under macOS 27.3:
- macOS keeps a 59-point slot in the menu bar for the camera (3.4 % of the width; a notch takes about 10.7 %).
- The capsule is 58 × 31 points, and its top is 8.5 points under the screen's edge.
- To show something beside the camera, Apple's island grows 2 points upward around the capsule and keeps 8 points
  clear of it each side. Open, it starts 2.5 points above the capsule, with 32-point continuous corners.
- While any app has the microphone or camera open, Apple's island puts that app's capsule beside the camera. With
  "Hey Zen" on, that's Zen all the time.
- Apple's island window takes the clicks and taps on the capsule.

**Before this.** Zen took the 59-point slot for a narrow notch. Its pill hung from the top edge as a black notch shape
over the lit screen around the camera (PixelZen never draws a notch of its own), and Apple's capsule, above every
app, sat on top of its middle.

**As built (6 December), without the hardware.** Zen grows out of the camera the way Apple's island does, keeps its
words under the camera's floor, and never draws over the camera.
- *Telling it apart* ([camera-island.swift](../../src/swift/notch/camera-island.swift)). A Mac on Apple's list
  (`CameraIsland.models`, from "Identify your MacBook Pro model") always has the island; a newer one is told by its
  slot, under 6 % of the screen's width. `NotchGeometry` now has a kind, `virtual`, `notch` or `cameraIsland`
  ([notch-geometry.swift](../../src/swift/notch/notch-geometry.swift)). A screen with no slot (an external display)
  has neither.
- *Its sizes.* The capsule is centred in the slot and scaled with it (slot ÷ 59), so it holds at every resolution
  setting and on the 14-inch, which has the same camera at the same density: 116 × 62 pixels everywhere. Apple's gaps
  are points of its own and aren't scaled. `IslandChrome` turns them into Zen's: the resting pill from 2 points above
  the capsule to its floor (33 points at the measured size), open surfaces from 2.5 points above it, content from
  6 points under its floor (39.5 points from the top of an open surface).
- *The resting pill* ([notch-island.swift](../../src/swift/island/notch-island.swift)). At rest nothing is drawn: the
  camera is the island. On hover, while Zen works or while it's paused, a capsule floats around the camera with
  Zen's wings either side, 8 points clear of it, never a flare into the top edge. While an app has the microphone
  open (`RecordingApps.isAnyAppRecording`, Zen's own listening included, looked at every 2 seconds while the pill
  shows), the wings move out by `CameraIsland.appleWing`, 40 points each side, to leave room for Apple's capsule.
- *The card and the voice bar* ([hud.swift](../../src/swift/hud/hud.swift)). Both start 2.5 points above the capsule,
  grow out of it (`IslandReveal`, a mask that opens from the capsule's own shape) and fold back into it, with
  continuous corners (30 points on the card) and no shoulders. Their words start under the camera's floor.
- *Touch* ([island-touch.swift](../../src/swift/island/island-touch.swift)). On a screen that takes touch
  (`NSScreen.touchCapabilities` on macOS 27, read through the Objective-C runtime since our SDK predates it), a
  finger doesn't move the pointer first, and the resting pill only takes events while the pointer is on it. So while
  the pill shows something, a transparent panel (`IslandTouchTarget`) sits exactly over it, with gesture recognizers,
  which get a finger's touches directly: a tap or a half-second touch-and-hold opens Zen, a pull down 34 points lets
  Zen out onto the desktop, a secondary click opens the menu. It answers the pointer the same way, which is how it's
  tested here. The camera itself belongs to Apple's island, which is above Zen.
- *What's logged.* Each screen Zen places itself on gets one line: "island: Built-in Display 1736×1133 (3472×2266 px)
  · camera island · pill 58×31 at 8.5 · slot 59 (3.4 %) · safe top … · menu bar … · Mac17,10 · touch …". On the
  hardware, it's the first thing to read. The touch target ("island: touch target over the pill", "… away"), taps
  ("island: opened by a tap on the pill"), pulls and Apple's capsule ("island: room for Apple's capsule beside the
  camera", "… is gone") are logged too.
- *Without the hardware.* The dev hook `cameraIsland` makes every screen play the 16-inch's island at its measured
  size, and puts a black capsule where the camera would be, in a window above Zen's as Apple's is (it takes clicks,
  as Apple's would). `touch` puts the touch target up as on a touch screen, `busy` plays an app with the microphone
  open. `screens` logs each screen's line, `islandFrames` where every part of the island is. `--render-island` and
  `--render-hud` draw the island's looks (island-*.png) next to the notch's.
- *On notched Macs, at rest.* Working on the island showed the resting pill drawing a little black past the notch's
  sides. At rest it's now exactly the notch, shoulders included (`PillMetrics.restInnerWidth`); open, it's wider than
  the notch with Zen either side (`openMinWidth`). `atRestNothingShowsBesideTheNotch` checks five notch widths, and
  `--render-island`'s resting-rest-notch.png shows the black inside the notch's outline.

**Tested here (6 December), on this MacBook Air with the dev hook.**
- `Scripts/island-test.sh` reads this Mac's real line first ("Built-in Retina Display 1470×956 (2560×1664 px) · notch
  179×32 · …": at rest nothing beside the notch), then plays the island and checks each part: the camera 58 × 31 at
  8.5 points down; the resting pill 58 × 33 from 6.5, centred on it; the stand-in for Apple's capsule over it; no
  touch target without touch; while Zen works, wings 74 points apart (58 and 8 each side), centred and on screen;
  with an app's capsule beside the camera, 154 apart, and 74 again once it goes; open surfaces from 6 points down,
  content 39.5 points in; with touch, the touch target exactly over the pill and gone with the task; a tap on the pill
  opens Zen, a click on the camera stays Apple's (two new cases of the click self-test); after, the screen line is as
  it was and everything is put back. It moves the pointer for about 10 seconds and stops if someone uses the Mac.
- Dev build 186: every row passed but one. Under the simulation the screen line still gave this Mac's 179-point
  slot; it now gives the slot Zen goes by (59). The re-run on the next build, and the full Swift run, wait for disk
  space: the last full run had 933 passing, and its two failures were the test's own slip (`58 + 16` compared as a
  whole number), fixed. Lint is clean.

**Measured, estimated, not known.**

| What | Value used | From |
| --- | --- | --- |
| The camera's slot | 59 of 1,736 points | Droppy, measured |
| The capsule | 58 × 31 points, top 8.5 under the edge | Droppy, measured |
| Apple's island: grows up, gap beside the camera, opens from | 2, 8 and 2.5 points | Droppy, measured |
| The models | Mac17,10 to Mac17,13 | Apple's support article 108052 |
| The panels | 3,024 × 1,986 and 3,472 × 2,266 at 254 ppi | Apple's specs |
| Apple's capsule for an app with the microphone open | 40 points each side | estimate |
| `safeAreaInsets.top` and the menu bar's height | 41 points in the tests | not known |
| What `touchCapabilities` returns | anything but 0 means touch | not known |
| Whether a tap or hold on the camera reaches Zen | no: Apple's window is above | not known |
| Whether a finger moves the pointer | no | not known |

**On the hardware.** Each step is a few minutes; the first one tells whether the rest apply.
1. Launch a dev build and read the "island:" line (or say the dev hook `screens`). The slot, the pill, the safe top,
   the menu bar and the touch value are what to compare with the table. A slot that isn't 3.4 % of the width at
   every resolution setting means the scale is wrong.
2. `islandFrames` with the pointer on the camera: the resting pill's top should be 2 points above the camera's and
   its floor level with the camera's. Check that nothing of Zen's is drawn over the camera at each resolution
   setting.
3. With "Hey Zen" on, measure Apple's capsule beside the camera (a screenshot shows Apple's island but not the
   camera). Set `CameraIsland.appleWing` to its width past the camera plus 8.
4. With the pointer: hover, click, right-click, pull Zen out, open a card, use the voice bar. With a finger: tap,
   touch-and-hold and pull on Zen's wings, and on the camera (that one is Apple's: note what it does).
5. A second display: Zen's island follows the pointer as before; the external display has no island.
6. Settle the unknowns in the table and in `CameraIsland`'s constants, and run the island's tests again.

Sources: [Apple's newsroom](https://www.apple.com/newsroom/2026/10/apple-unveils-groundbreaking-macbook-pro-with-proled-xdr-display/),
[the specs](https://www.apple.com/macbook-pro/proled-xdr-display/specs/),
[Identify your MacBook Pro model](https://support.apple.com/en-us/108052),
[support 148302](https://support.apple.com/en-us/148302),
[NSScreen](https://developer.apple.com/documentation/appkit/nsscreen) and its
[touchCapabilities](https://developer.apple.com/documentation/appkit/nsscreen/touchcapabilities-swift),
[Adopting gesture recognizers in your app](https://developer.apple.com/documentation/appkit/adopting-gesture-recognizers-in-your-app),
[Apple's tech talk](https://developer.apple.com/videos/play/tech-talks/111467/), Droppy's
[camera island](https://getdroppy.app/blog/droppy-camera-island-macbook-pro) and
[Apple's Dynamic Island on macOS 27](https://getdroppy.app/blog/droppy-apple-dynamic-island-macos-27),
[notch dimensions](https://crestnotch.app/macbook-notch-dimensions), MacRumors on
[the pill-shaped island](https://www.macrumors.com/2026/10/28/pill-shaped-macos-27-dynamic-island-macbook-pro/) and
[controls for touch](https://www.macrumors.com/2026/10/29/macos-adapts-controls-touch-macbook-pro/),
[Six Colors](https://sixcolors.com/post/2026/11/macbook-pro-with-proled-review-you-could-even-say-it-glows/),
[Macworld](https://www.macworld.com/article/3279129/touchscreen-macbook-pro-proled-display-review.html),
[OneNotch](https://www.tryonenotch.com/blog/dynamic-island-on-mac) and
[9to5Mac](https://9to5mac.com/2026/10/07/redesigned-macbook-pro-will-reportedly-include-these-three-changes/).

---

## Before each release

1. `./test.sh` passes.
2. The harnesses of every package in it pass (`dictation-test.sh`, `task-test.sh`…), plus `click-test.sh` and
   `idle-test.sh` (idle CPU, and a card that waits).
3. The TESTING.md sections it touches pass by hand on this Mac, on both engines.
4. A dev build with the release's version (`ZEN_VERSION=… ZEN_BUILD=… ./build.sh --install`) is used for a day.
5. The changelog entry is written in customers' words, in site/changelog.json before the build: the app carries
   that file for its What's new card (build.sh warns when a shipping build's version has no entry). The public
   roadmap page names no versions or dates.
6. You say go. Then `./release.sh`.
