#!/bin/zsh
# Checks honest task records and carrying on cut-off tasks (docs/zen/FOUNDATION-PLAN.md §2 and §3).
#
# Part 1, the brain alone (no app, no Claude, no ChatGPT): the brain built into build/PixelZen.app runs in a temporary
# HOME with a tasks.jsonl made here, as each engine. A task it finds queued, running or waiting was cut off: it must
# come back interrupted (saved, and the app told), while finished ones, today's records and a newer version's lines
# are left as they were. A file past a megabyte is compacted and loads the same.
#
# Part 2, Continue and Discard (Scripts/task-continue-test.ts): the brain runs a task with a stand-in for Claude Code
# (no Claude, no network), is killed at random moments, and the task is carried on or discarded. Every file must be
# written once, the summary sent once (asking first if after the kill), and the task saved as it ended.
#
# Part 3, the running app (a local build with dev hooks on): the dev hook `task` shows task cards as if the brain had
# sent them, on either engine. One found cut off must show how far it got and the engine it ran on, with Continue and
# Discard, be told of once (a card), and go when discarded. One that ran on the other engine: its card says to switch to
# that engine (OK only), and Continue on it says so too; with one cut off on each, the card offers Continue for this
# engine's and says to switch for the other. Then a running one's brain is killed (kill -9): its card
# must say Interrupted, not Done and not gone, without Continue (the brain never saved it), the app must start a new
# brain, and no ChatGPT helper may be left behind. It shows a "Task interrupted" card for a few seconds.
# Stop means stop (§4): after Stop on a task's card, what it still asks of the Mac is refused, also when a "running"
# sent before the brain heard comes in, until the brain carries it on; Esc stops a task that is using the screen, and
# only then; your own request, stopped, is refused until you ask again. These use harmless actions (the pointer's
# position, Finder's controls) and show "Stopped" notices.
#
# Part 4, one task at a time (Scripts/screen-test.ts): the brain with a stand-in for Claude Code that clicks and types
# through Zen's own tools, this script playing the app. Stop, STOP_RUNS times, at random moments: nothing reaches the
# app once the brain has stopped the task. Two tasks typing never interleave; your own request goes first.
#
# Part 5, tasks under trouble on each engine (Scripts/task-chaos-test.ts): the brain with a stand-in for Claude Code and
# one for Codex's app-server, CHAOS_RUNS scripted tasks per engine, each killed, quit, discarded, stopped or cut off
# from the network at a random moment. Every task must end in an accurate state, nothing may be done after Stop, and no
# side effect may happen twice.
#
# Usage: Scripts/task-test.sh [brain|continue|app|screen|chaos|all]   (default all)   RUNS / DISCARDS: part 2's runs
#   (10, 3)   STOP_RUNS: part 4's Stop runs (20)   CHAOS_RUNS: part 5's runs per engine (20)
set -euo pipefail
cd "$(dirname "$0")/.."
PART="${1:-all}"
APP_PATH="$PWD/build/PixelZen.app"
APP_BRAIN="$APP_PATH/Contents/Resources/brain/zen-brain"
BRAIN="${ZEN_BRAIN:-$APP_BRAIN}"  # parts 1 and 2: another brain to test (`bun build … --compile`)
WORK="${TMPDIR:-/tmp}/zen-task-test"
rm -rf "$WORK"; mkdir -p "$WORK"
FAILED=0
ok() { print -r -- "  ✔ $1"; }
fail() { print -r -- "  ✘ $1"; FAILED=1; }
check() {  # description, then a command that must succeed
  local what=$1; shift
  if "$@"; then ok "$what"; else fail "$what"; fi
}

# MARK: Part 1: the brain alone

[[ -x "$BRAIN" ]] || { echo "No brain at $BRAIN: run ./build.sh first"; exit 1; }

# Runs the brain in HOME=$1 as engine $2 until it's ready, then lets it go. Its output: $WORK/out.txt.
run_brain() {
  local fifo="$WORK/in"
  rm -f "$fifo"; mkfifo "$fifo"
  mkdir -p "$1/tmp"
  HOME="$1" TMPDIR="$1/tmp" ZEN_ENGINE="$2" ZEN_CLAUDE_PATH=/nonexistent/claude ZEN_CODEX_PATH=/nonexistent/codex \
    CODEX_HOME="$1/.codex" "$BRAIN" < "$fifo" > "$WORK/out.txt" 2> "$WORK/err.txt" &
  local pid=$! input
  # Its input stays open (closing it ends the brain) until it's ready. A descriptor zsh picks: whoever runs this script
  # may be using the low ones.
  exec {input}> "$fifo"
  local ready=0
  for _ in {1..300}; do
    if grep -q '"type":"ready"' "$WORK/out.txt" 2>/dev/null; then ready=1; break; fi
    sleep 0.05
  done
  sleep 0.5  # its last queued writes
  exec {input}>&-
  for _ in {1..50}; do kill -0 $pid 2>/dev/null || break; sleep 0.1; done
  kill $pid 2>/dev/null || true  # still there after 5 s: this test's brain only
  wait $pid 2>/dev/null || true
  (( ready )) || { print -r -- "  ✘ the brain never got ready:"; tail -5 "$WORK/out.txt" "$WORK/err.txt"; return 1; }
}
events() { grep '"type":"task"' "$WORK/out.txt" || true; }
lines_of() { grep -c . "$1"; }

fixture_home() {  # → a temporary HOME holding a tasks.jsonl like a crashed brain leaves
  local home="$WORK/home-$1"
  mkdir -p "$home/.pixelzen"
  cat > "$home/.pixelzen/tasks.jsonl" <<'JSONL'
{"taskId":"told","name":"Old task","sessionId":"s-old","threadId":"th","at":"2026-11-30T10:00:00.000Z"}
{"taskId":"trun","name":"Rename files","sessionId":"s-run","threadId":"th","at":"2026-12-05T10:00:00.000Z"}
{"taskId":"trun","state":"running","at":"2026-12-05T10:00:01.000Z"}
{"taskId":"trun","step":1,"tool":"Bash","summary":"Rename file 1","at":"2026-12-05T10:00:02.000Z"}
{"taskId":"trun","step":2,"tool":"Bash","summary":"Rename file 2","at":"2026-12-05T10:00:03.000Z"}
{"taskId":"twait","name":"Book a table","sessionId":"s-wait","threadId":"th","at":"2026-12-05T10:00:00.000Z"}
{"taskId":"twait","state":"waiting","at":"2026-12-05T10:01:00.000Z"}
{"taskId":"tdone","name":"Expense report","sessionId":"s-done","threadId":"th","at":"2026-12-05T09:00:00.000Z"}
{"taskId":"tdone","state":"done","at":"2026-12-05T09:30:00.000Z"}
{"taskId":"tnew","kind":"checkpoint","data":{"files":3}}
{"taskId":"tpause","name":"Paused one","sessionId":"s-pause","threadId":"th","at":"2026-12-05T09:00:00.000Z"}
{"taskId":"tpause","state":"paused","at":"2026-12-05T09:10:00.000Z"}
JSONL
  print -r -- "$home"
}

brain_rows() {
  local engine=$1
  print -r -- "Brain alone ($engine)"
  local home="$(fixture_home $engine)" file
  file="$home/.pixelzen/tasks.jsonl"
  local before=$(lines_of "$file")
  # What a killed brain leaves: the SDK's copy of a resumed session (Zen's), and one of another app's.
  mkdir -p "$home/.pixelzen/threads" "$home/tmp/claude-resume-zen/projects/-p" "$home/tmp/claude-resume-other/projects/-p"
  print -r -- '{}' > "$home/.pixelzen/threads/s-run.jsonl"
  print -r -- '{}' > "$home/tmp/claude-resume-zen/projects/-p/s-run.jsonl"
  print -r -- '{}' > "$home/tmp/claude-resume-zen/.credentials.json"
  print -r -- '{}' > "$home/tmp/claude-resume-other/projects/-p/s-elsewhere.jsonl"
  run_brain "$home" $engine || return 0
  local told="$(events)"
  check "the running and the waiting task are interrupted, and the app told" \
    test "$(print -r -- "$told" | grep -c '"status":"interrupted"')" = 2 -a \
    -n "$(print -r -- "$told" | grep '"job":"trun"')" -a -n "$(print -r -- "$told" | grep '"job":"twait"')"
  check "nothing else is said about a task" test "$(print -r -- "$told" | grep -c .)" = 2
  check "each is saved interrupted, the running one at step 2" \
    test "$(tail -2 "$file" | grep -c '"state":"interrupted"')" = 2 -a \
    -n "$(grep '"taskId":"trun","state":"interrupted"' "$file" | grep '"step":2')"
  check "everything else in the file is as it was (a newer version's line too)" \
    test "$(head -$before "$file" | shasum)" = "$(fixture_home check-$engine >/dev/null; shasum < "$WORK/home-check-$engine/.pixelzen/tasks.jsonl")"
  check "it logs why" grep -q 'task trun \\"Rename files\\" interrupted: it was running' "$WORK/out.txt"
  check "the copy of a session (and the login) a killed brain left is removed; another app's is kept" \
    test ! -e "$home/tmp/claude-resume-zen" -a -e "$home/tmp/claude-resume-other" -a \
    -n "$(grep 'removed 1 resume folder' "$WORK/out.txt")"
  local after=$(lines_of "$file")
  run_brain "$home" $engine || return 0
  check "the next start finds them interrupted already: nothing said or written" \
    test -z "$(events)" -a "$(lines_of "$file")" = "$after"
}

compaction_row() {
  print -r -- "Brain alone (a file past a megabyte)"
  local home="$WORK/home-big" file
  mkdir -p "$home/.pixelzen"; file="$home/.pixelzen/tasks.jsonl"
  bun -e '
    const out = []
    for (let t = 0; t < 40; t++) {
      const taskId = `t${t}`
      out.push({ taskId, name: `Task ${t}`, sessionId: `s${t}`, threadId: "th", at: "2026-12-01T08:00:00.000Z" })
      out.push({ taskId, state: "running", at: "2026-12-01T08:00:01.000Z" })
      for (let s = 1; s <= 200; s++)
        out.push({ taskId, step: s, tool: "Bash", summary: `Step ${s} of task ${t} ${"x".repeat(60)}`, at: "2026-12-01T08:01:00.000Z" })
      out.push({ taskId, state: t % 2 === 0 ? "done" : "failed", at: "2026-12-01T09:00:00.000Z", error: t % 2 ? "boom" : undefined })
      out.push({ taskId, kind: "checkpoint", note: "from a newer PixelZen" })
    }
    await Bun.write(process.argv[1], out.map((l) => JSON.stringify(l)).join("\n") + "\n")
  ' "$file"
  local size=$(stat -f %z "$file")
  cp "$file" "$WORK/big-before.jsonl"
  run_brain "$home" claude || return 0
  local now=$(stat -f %z "$file")
  check "it's compacted as the brain starts ($size → $now bytes)" test $now -lt $(( size / 3 ))
  check "it logs it" grep -q 'tasks index: compacted from' "$WORK/out.txt"
  check "it folds to the same tasks" bun -e '
    import { foldTaskLines } from "./src/typescript/tasks"
    const [a, b] = await Promise.all(process.argv.slice(1).map((f) => Bun.file(f).text()))
    const same = JSON.stringify(foldTaskLines({ text: a })) === JSON.stringify(foldTaskLines({ text: b }))
    process.exit(same && foldTaskLines({ text: b }).length === 40 ? 0 : 1)
  ' "$WORK/big-before.jsonl" "$file"
  check "a newer version's lines are kept" test "$(grep -c '"kind":"checkpoint"' "$file")" = 40
}

if [[ $PART == brain || $PART == all ]]; then
  brain_rows claude
  brain_rows chatgpt
  compaction_row
fi

# MARK: Part 2: Continue and Discard

if [[ $PART == continue || $PART == all ]]; then
  print -r -- "Continue and Discard (the brain, with a stand-in for Claude Code)"
  if ! bun Scripts/task-continue-test.ts "${RUNS:-10}" "${DISCARDS:-3}" | sed 's/^/  /'; then FAILED=1; fi
fi

# MARK: Part 3: the running app

if [[ $PART == app || $PART == all ]]; then
  print -r -- "The running app"
  LOG="$HOME/.pixelzen/zen.log"
  pgrep -qf "$APP_PATH/Contents/MacOS/PixelZen" || { echo "  ✘ the dev build isn't running ($APP_PATH)"; exit 1; }
  POST="$WORK/post.js"
  cat > "$POST" <<'JS'
function run(argv) {
  ObjC.import("Foundation")
  const keys = [], values = []
  for (let i = 1; i + 1 < argv.length; i += 2) { keys.push($(argv[i])); values.push($(argv[i + 1])) }
  const info = $.NSDictionary.dictionaryWithObjectsForKeys($(values), $(keys))
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    argv[0], $(), info, true)
}
JS
  zen() { osascript -l JavaScript "$POST" com.pixelzen.app.action action "$@" >/dev/null; }
  START=$(wc -l < "$LOG" | tr -d ' ')
  since() { tail -n +"$((START + 1))" "$LOG"; }
  await() {  # pattern [seconds]
    for _ in $(seq $(( ${2:-8} * 10 ))); do [[ -n "$(since | grep -E -- "$1")" ]] && return 0; sleep 0.1; done
    return 1
  }
  island_line() {  # job → its card's line in the island: id, name, what it says, its last line, buttons, steps, engine
    rm -f "$WORK/island.txt"
    zen islandTasks out "$WORK/island.txt"
    for _ in {1..50}; do [[ -e "$WORK/island.txt" ]] && break; sleep 0.1; done
    grep "^$1	" "$WORK/island.txt" || true
  }
  card() { island_line "${1:-$JOB}" | cut -f2-4; }  # [job] → name, what it says, its last line
  card_more() { island_line "${1:-$JOB}" | cut -f5-6; }  # [job] → "continue,discard" or "-", then "<steps>:<labels>"
  card_engine() { island_line "${1:-$JOB}" | cut -f7; }  # [job] → the engine its task runs on
  said() { since | grep -cE -- "$1" || true; }  # pattern → how many times it's in the log since the start
  idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
  while (( $(idle_seconds) < 3 )); do print -r -- "  … waiting until the Mac is idle"; sleep 2; done

  ENGINE=$(bun -e 'console.log((await Bun.file(process.argv[1]).json().catch(() => ({}))).engine ?? "claude")' \
    "$HOME/.pixelzen/config.json")
  SILENT=$(bun -e 'console.log((await Bun.file(process.argv[1]).json().catch(() => ({}))).isSilentMode === true)' \
    "$HOME/.pixelzen/config.json")

  if [[ $ENGINE == chatgpt ]]; then
    OTHER=claude HERE_TITLE=ChatGPT OTHER_TITLE=Claude
  else
    OTHER=chatgpt HERE_TITLE=Claude OTHER_TITLE=ChatGPT
  fi
  told() {  # → the log's last "tasks cut off: said · …" (or "shown, not said · …") line, from the "·" on
    since | grep -E "tasks cut off: (said|shown, not said) · " | tail -1 | sed 's/.* · //'
  }

  print -r -- "  A task the brain found cut off, that ran on the other engine ($OTHER)"
  OFF="toff$RANDOM"
  zen task job $OFF name "Other engine task" status interrupted step 1 steps "Write file 1" engine $OTHER
  check "it's logged with how far it got, and its engine" \
    await "task $OFF \[Other engine task\]: interrupted · step 1 on $OTHER"
  check "its card says Interrupted, cut off after step 1" \
    test "$(card $OFF)" = "Other engine task	Interrupted	Cut off after step 1"
  check "with Continue and Discard, and what it had done" test "$(card_more $OFF)" = "continue,discard	1:Write file 1"
  check "and the engine it ran on" test "$(card_engine $OFF)" = $OTHER
  zen tellCutOff
  check "it's told of once the brain is ready" await "tasks cut off: $OFF \[Other engine task\] after step 1 on $OTHER"
  check "the card says which engine carries it on" await "tasks cut off: (said|shown, not said) · "
  check "(\"…It ran on $OTHER_TITLE: switch to $OTHER_TITLE to carry it on.\", OK only)" test "$(told)" = \
    "Zen restarted in the middle of it, after step 1. It ran on $OTHER_TITLE: switch to $OTHER_TITLE to carry it on. [OK]"
  sleep 1
  zen pressCard button secondary
  check "its card has one button" await "dev pressCard: no such button"
  zen pressCard
  check "OK closes it" await "dev pressCard: OK"
  zen pressTask job $OFF button continue
  check "Continue on the task's own card says it needs $OTHER_TITLE" await "task $OFF: continue needs $OTHER_TITLE"
  check "and the card stays, with Continue" test "$(card_more $OFF | cut -f1)" = "continue,discard"
  sleep 3  # the notice

  print -r -- "  Tasks found cut off on each engine ($ENGINE and $OTHER)"
  CUT="tcut$RANDOM"
  zen task job $CUT name "Cut-off task" status interrupted step 3 steps "Write file 1|Write file 2|Write file 3" \
    engine $ENGINE
  check "it's logged with how far it got" await "task $CUT \[Cut-off task\]: interrupted · step 3 on $ENGINE"
  check "its card says Interrupted, cut off after step 3" \
    test "$(card $CUT)" = "Cut-off task	Interrupted	Cut off after step 3"
  check "with Continue and Discard, and what it had done" \
    test "$(card_more $CUT)" = "continue,discard	3:Write file 1|Write file 2|Write file 3"
  check "and the engine it ran on" test "$(card_engine $CUT)" = $ENGINE
  zen task job $OFF name "Other engine task" status interrupted step 1 steps "Write file 1" engine $OTHER
  await "task $OFF \[Other engine task\]: interrupted" || true
  zen tellCutOff
  check "they're told of together once the brain is ready, with how far each got" \
    await "tasks cut off: $CUT \[Cut-off task\] after step 3 on $ENGINE, $OFF \[Other engine task\] after step 1 on $OTHER"
  if [[ $SILENT == true ]]; then
    check "Zen is silent: the card is shown, not said" await "tasks cut off: shown, not said · .*them"
  else
    check "and said aloud as the card shows" await "tasks cut off: said · .*them"
  fi
  check "Continue carries on the one that ran on $HERE_TITLE; the card says how to carry on the other" test "$(told)" = \
    "Zen restarted in the middle of them. Carry on the one that ran on $HERE_TITLE? For Other engine task, switch to $OTHER_TITLE. [Continue, Not now]"
  sleep 1
  zen pressCard button secondary
  check "Not now closes it" await "dev pressCard: Not now"
  zen tellCutOff
  check "it's told of once only" await "dev tellCutOff: 0 task"
  check "(no second card)" test "$(said "tasks cut off: $CUT")" = 1
  check "(nor said twice)" test "$(said "tasks cut off: (said|shown, not said)")" = 2
  zen pressTask job $CUT button discard
  check "Discard goes to the brain" await "task $CUT: discard"
  check "which saves it stopped (this one it never had)" await "brain: discard for unknown task $CUT"
  check "and its card goes" test -z "$(card $CUT)"
  zen pressTask job $OFF button discard
  check "the other one's Discard goes to the brain too" await "brain: discard for unknown task $OFF"
  check "(its card goes)" test -z "$(card $OFF)"
  sleep 3  # the notices

  print -r -- "  Stop means stop"
  control() {  # job ("": your request; -: yours, as if you'd just asked), ControlAction JSON → OK or ERROR
    rm -f "$WORK/control.txt"
    if [[ $1 == - ]]; then
      zen control json "$2" out "$WORK/control.txt"
    else
      zen control job "$1" json "$2" out "$WORK/control.txt"
    fi
    for _ in {1..50}; do [[ -s "$WORK/control.txt" ]] && break; sleep 0.1; done
    head -1 "$WORK/control.txt" 2>/dev/null | cut -d' ' -f1
  }
  POINTER='{"name":"cursor_position"}'
  STOPPED="tstop$RANDOM"
  zen task job $STOPPED name "Stop task" status running
  await "task $STOPPED \[Stop task\]: running" || true
  check "a running task's action is done" test "$(control $STOPPED $POINTER)" = OK
  zen pressTask job $STOPPED button stop
  check "Stop on its card" await "task $STOPPED: stop"
  check "what it asks for afterwards is refused, not done" test "$(control $STOPPED $POINTER)" = ERROR
  check "and logged" await "control cursor_position refused: task $STOPPED was stopped"
  check "another task goes on" test "$(control "tother$RANDOM" $POINTER)" = OK
  zen task job $STOPPED name "Stop task" status running
  await "dev task: $STOPPED \[Stop task\] running" || true
  check "a \"running\" sent before the brain heard of the stop changes nothing" \
    test "$(control $STOPPED $POINTER)" = ERROR
  zen task job $STOPPED name "Stop task" status stopped
  zen task job $STOPPED name "Stop task" status running
  await "task $STOPPED \[Stop task\]: running" || true
  check "once the brain said it stopped, its carrying the task on lets it act again" \
    test "$(control $STOPPED $POINTER)" = OK
  zen task job $STOPPED name "Stop task" status gone

  ESC="tesc$RANDOM"
  zen task job $ESC name "Esc task" status running
  await "task $ESC \[Esc task\]: running" || true
  zen escape
  check "Esc stops nothing while no task uses the screen" await "dev escape"
  check "(none stopped)" test "$(said "esc: stops")" = 0
  control $ESC '{"name":"ui_elements","app":"Finder"}' >/dev/null
  zen escape
  check "Esc while a task uses the screen stops it" await "esc: stops task $ESC$"
  check "at once" await "task $ESC: stop"
  check "and nothing more of it is done" test "$(control $ESC $POINTER)" = ERROR
  zen task job $ESC name "Esc task" status gone

  zen stop
  check "your own request, stopped, is refused" test "$(control "" $POINTER)" = ERROR
  check "and logged" await "control cursor_position refused: your request was stopped"
  check "until you ask again" test "$(control - $POINTER)" = OK
  check "(then it goes on)" test "$(control "" $POINTER)" = OK
  sleep 2  # the Stopped notices

  print -r -- "  A task whose brain is killed"
  JOB="tdev$RANDOM"
  BRAIN_PID=$(pgrep -f "$APP_BRAIN" | head -1)
  HELPERS=$(pgrep -f "codex app-server" | wc -l | tr -d ' ')
  zen task job $JOB name "Harness task" status running
  check "a running task shows a card" await "task $JOB \[Harness task\]: running"
  check "it says Working on it" test "$(card)" = "Harness task	Working on it	Working on it"
  check "with no buttons" test "$(card_more)" = "-	0:"
  zen task job $JOB name "Harness task" status waiting
  await "task $JOB \[Harness task\]: waiting" || true
  check "waiting for you, it says so" test "$(card)" = "Harness task	Waiting for you	Waiting for you"
  zen task job $JOB name "Harness task" status running
  await "dev task: $JOB \[Harness task\] running" || true
  kill -9 "$BRAIN_PID"
  check "the brain is killed and the app sees it" await "brain: exited with 9"
  check "the task is logged interrupted" await "task $JOB \[Harness task\]: interrupted \(the brain restarted\)"
  check "the card says Interrupted, not Done and not gone" test "$(card)" = "Harness task	Interrupted	Ended · just now"
  check "without Continue: the brain never saved it" test "$(card_more)" = "-	0:"
  NEW_PID=""
  for _ in {1..100}; do NEW_PID=$(pgrep -f "$APP_BRAIN" | head -1 || true); [[ -n "$NEW_PID" && "$NEW_PID" != "$BRAIN_PID" ]] && break; sleep 0.1; done
  check "a new brain started" test -n "$NEW_PID" -a "$NEW_PID" != "$BRAIN_PID"
  sleep 4
  check "no ChatGPT helper left behind" test "$(pgrep -f "codex app-server" | wc -l | tr -d ' ')" -le "$HELPERS"
  check "the card is still there, interrupted" test "$(card)" = "Harness task	Interrupted	Ended · just now"
  check "and it's told of once the new brain is ready, as not begun" await "tasks lost before they began: Harness task"
  zen task job $JOB name "Harness task" status gone
  check "the test card is taken away again" test -z "$(card)"
fi

# MARK: Part 4: one task at a time

if [[ $PART == screen || $PART == all ]]; then
  print -r -- "One task at a time, and Stop (the brain, with a stand-in for Claude Code using the screen)"
  if ! bun Scripts/screen-test.ts "${STOP_RUNS:-20}" | sed 's/^/  /'; then FAILED=1; fi
fi

# MARK: Part 5: tasks under trouble, on each engine

if [[ $PART == chaos || $PART == all ]]; then
  print -r -- "Tasks under trouble (the brain, with stand-ins for Claude Code and for Codex)"
  if ! bun Scripts/task-chaos-test.ts both "${CHAOS_RUNS:-20}" | sed 's/^/  /'; then FAILED=1; fi
fi

(( FAILED )) && { echo "✘ Some checks failed"; exit 1; }
echo "✓ All checks passed"
