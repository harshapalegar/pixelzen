# Multitasking and walkthrough fixes (1.5.1)

From the log of 16 December 2026 (1.5.0): a walkthrough that sat in the notch as "Paused · 1/10" for the rest of the
evening, and a background task that was refused the screen four times in a row after the person had said "take control and
do it". Each entry says what was seen, why, the fix, and the test that keeps it fixed.

Status: all of it is in the code, with tests. `Scripts/task-test.sh` (brain, continue, screen, chaos) passes on the built
brain. On a Mac with the new build, three jobs from one request ran as three tasks, and both screen tasks paused at a
takeover and finished after Continue.

## A. Tasks

| # | Seen | Why | Fix |
|---|---|---|---|
| A1 | `control ui_elements refused: task … yielded to the user`, on every try, after each spoken follow-up | Taking the mouse back puts the task in `yieldedOwners`. Only a message typed in the Threads window took it out again (`startsOver`); one passed on by the conversation (`message_task`) never did | The brain marks a task's event `isCarriedOn` when it's sent something; the app then gives it the screen back (`resumeAfterYield`). A Stop is still a Stop: only the yield is lifted. The task is told it has the screen again and to look first. The model can't do this by itself: you have to have said something since you took the mouse |
| A2 | "… is done. Removing it from history is still pending": a task that had to stop was announced and saved as done | A turn that ended was `done` unless it failed | A task refused the screen because you took over ends `paused`: said and shown as paused, with Continue on its card, listed as paused to the model, kept over a restart |
| A3 | Once it was told to look for another way, the task drove Chrome with Codex's own `cua_repl` tool (25 steps), which knows nothing of the takeover, Stop or the trust settings | `-c plugins."name".enabled=false`: Codex doesn't read quotes in a `-c` path, so no plugin was ever turned off. A quoted MCP server name is worse: Codex refuses to start | Names that need quotes go in a TOML table value; `features.plugins=false` turns off those installed outside `config.toml` too |
| A4 | Web searches and plugin calls are saved and shown as steps with no words | The query only comes with the finished item | The step's words are read again when it finishes |
| A5 | While anything was paused, the notch hid the tasks at work | The walkthrough's line came before the tasks' | A paused walkthrough gives way to running tasks; a paused task isn't counted as running |
| A6 | Several things asked in one breath went to one task | The prompt didn't say otherwise | The prompt says: one task per independent job, started together; steps that depend on each other stay in one |
| A7 | With two tasks on the screen, taking the mouse from one gave it to the next 5 ms later, which was paused too (seen trying 1.5.1) | The next in line had the screen as soon as the first let go | Nobody else gets it for 15 seconds, or until you say something or press Continue |

## B. Walkthroughs

| # | Seen | Why | Fix |
|---|---|---|---|
| B1 | "That didn't work" after the person clicked the ringed thumbnail | The control has no value to read and nothing else changed, so there was never evidence | A click on a control that can't be read counts as the step done, after 1.5 s (5 s in a browser, for a slow page). One with a value that stayed as it was still asks |
| B2 | "Okay, continue others" → `point_at` for step 2 refused; the model went on without the plan, which stayed at step 1 for good | Only the app could move the plan on, and the model didn't know where it was | After something you say, `point_at` may go to any step and the plan follows. With a walkthrough open, each request carries a line on where it is |
| B3 | "Continue" on a failed step did nothing at all | The command was taken, then had no effect | It goes past the failed step. A command that changes nothing goes to the model |
| B4 | "Paused · 1/10 · 1/10" in the notch, all evening | No end to a paused walkthrough; the count was drawn twice | Drawn once; after a minute paused, the notch is free again (the open card keeps Continue); after an hour without progress it ends, also across a relaunch |
| B5 | A new "show me how" couldn't start while an old plan was open | `guide_steps` refused any second plan | One asked for after you've spoken takes the old one's place |
| B6 | The ring's own 60 s limit counted as a failed step | `timeout` was treated like a control that vanished | The step stays open |
| B7 | A failed step's card never offered "Try again" | The card follows the plan's progress, and a failure didn't change it | A failure is part of the progress |

## C. Hearing and the log

| # | Seen | Why | Fix |
|---|---|---|---|
| C1 | Early starts sent to the engine with Cyrillic words in them, then dropped | The live words aren't checked; only what's said to the end is | With English only, live words in another alphabet don't start a request |
| C2 | "And go back to the notch" went to the AI | Only the bare command matched | "And", "so", "now", "then" in front are fine |
| C3 | 50 "ring hidden (offscreen)" lines in 8 seconds of scrolling | Logged each time the arrow moved | Logged when it goes out of view |

## Not changed

- Taking the mouse back still stops Zen at once, and it still doesn't start again by itself: it waits for a word or Continue.
- A walkthrough never presses anything.
