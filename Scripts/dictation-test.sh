#!/bin/zsh
# Checks where dictated words go (docs/zen/FOUNDATION-PLAN.md §1), in the running PixelZen. A dictation finished after
# you moved to another app, window or field is held on a card, not pasted where you are now, and "Paste into …" takes
# it back; a closed window or a quit app offers Copy; a password field never gets the words (nor the log, nor the
# history); a terminal gets them as one line.
# The dev hook `dictate` stands in for the mic. What's dictated into is a small app built here
# (Scripts/dictation-test-app.swift), in two copies, "Zen Dictation Test" and "Zen Dictation Other": it says what its
# fields hold, so this script needs no Accessibility or Apple Events of its own.
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch), with Accessibility granted. While it runs it takes the keyboard focus (don't type), uses the
# clipboard (its text is put back at the end), and adds its test words to the dictation history (taken out of the
# file at the end; Settings lists them until Zen restarts).
# Usage: Scripts/dictation-test.sh [runs]   (default 1; it stops at the first run with a failing row)
set -euo pipefail
cd "$(dirname "$0")/.."
RUNS="${1:-1}"
LOG="$HOME/.pixelzen/zen.log"
HISTORY="$HOME/.pixelzen/dictations.jsonl"
WORK="${TMPDIR:-/tmp}/zen-dictation-test"
mkdir -p "$WORK"
TEST="Zen Dictation Test"; TEST_ID=com.pixelzen.dictation-test
OTHER="Zen Dictation Other"; OTHER_ID=com.pixelzen.dictation-other

# The test app: built once, and again when its source changes.
BIN="$WORK/ZenDictationTest"
if [[ ! -x "$BIN" || Scripts/dictation-test-app.swift -nt "$BIN" ]]; then
  echo "→ Building the test app"
  swiftc -O Scripts/dictation-test-app.swift -o "$BIN"
fi
bundle() {  # name, bundle id
  local app="$WORK/$1.app"
  mkdir -p "$app/Contents/MacOS"
  cp "$BIN" "$app/Contents/MacOS/ZenDictationTest"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$1</string>
  <key>CFBundleIdentifier</key><string>$2</string>
  <key>CFBundleExecutable</key><string>ZenDictationTest</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
  codesign -s - -f "$app" >/dev/null 2>&1 || true
}
bundle "$TEST" $TEST_ID
bundle "$OTHER" $OTHER_ID
TEST_APP="$WORK/$TEST.app"
OTHER_APP="$WORK/$OTHER.app"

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
post() { osascript -l JavaScript "$POST" "$@" >/dev/null; }
zen() { post com.pixelzen.app.action action "$@"; }
tell() { local id=$1; shift; post "com.pixelzen.dictation-test.$id" do "$@"; }

dump() {  # bundle id → its "field=text" lines
  local out="$WORK/dump-$1.txt"
  rm -f "$out"
  tell $1 dump out "$out"
  for _ in {1..50}; do [[ -s "$out" ]] && break; sleep 0.1; done
  [[ -s "$out" ]] && cat "$out"
}
field() { dump $1 | sed -n "s/^$2=//p"; }

mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
since() { tail -n +"$((START + 1))" "$LOG"; }
# Whether the log since the mark has a line matching (grep reads it all: `grep -q` in a pipe can cut it short).
logged() { [[ -n "$(since | grep -E -- "$1")" ]]; }
logged_words() { [[ -n "$(since | grep -F -- "$1")" ]]; }
await() {  # pattern [seconds]: a log line since the mark
  local tries=$(( ${2:-8} * 10 ))
  for _ in $(seq $tries); do logged "$1" && return 0; sleep 0.1; done
  return 1
}
lately() { since | grep -E "dictation:|dev pressCard|dev dictate" | tail -3 | sed 's/^\[[^]]*\] //' | tr '\n' ';'; }

# Someone using the Mac decides what's in front, not this script: each row waits until there's been no key or click
# for a few seconds, and a row that another app took the front from runs again (Zen held the words, as it should).
idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
wait_idle() {
  local said=0
  while (( $(idle_seconds) < ${1:-3} )); do
    (( said )) || print -r -- "  … waiting until the Mac is idle"
    said=1
    sleep 1
  done
}
front_app() { lsappinfo info -only name "$(lsappinfo front)" | sed -n 's/.*"LSDisplayName"="\(.*\)".*/\1/p'; }
# An app other than this script's that was in front when the row began or ended.
intruder() {
  { since | sed -n -e 's/.*another app is in front: \(.*\))$/\1/p' -e 's/.*dev dictate: began in \(.*\)$/\1/p'
    front_app; } | grep -vxF -e "$TEST" -e "$OTHER" -e "" | tail -1 || true
}

ROW=""; RUN=0; FAILED=0; INTERRUPTED=0
ok() { print -r -- "  ✔ $ROW"; }
fail() {
  local who="$(intruder)"
  if [[ -n "$who" ]]; then
    print -r -- "  ↻ $ROW: $who came to the front (someone using the Mac?), so once more"
    INTERRUPTED=1
  else
    print -r -- "  ✘ $ROW: $1"
    FAILED=1
  fi
}

# In front, with the cursor in a field: `open` brings an app forward (an app can't be sure to by itself).
in_front() {  # app, bundle id, field
  open "$1"
  sleep 0.4
  tell $2 front field $3
  sleep 0.4
}
dictate() { mark; zen dictate text "$1" seconds "$2"; }
launch() {  # app, bundle id: running, and answering (just after a quit, `open` can fail for a moment)
  for _ in {1..5}; do
    [[ -n "$(dump $2)" ]] && return 0
    open "$1" 2>/dev/null || true
    for _ in {1..10}; do [[ -n "$(dump $2)" ]] && return 0; sleep 0.2; done
  done
  echo "✘ $1 didn't start"; exit 1
}

row_stay() {
  ROW="stayed put: pasted"
  in_front "$TEST_APP" $TEST_ID A
  dictate "stay put $RUN" 1
  await "dictation: pasted into $TEST\$" || { fail "not pasted: $(lately)"; return; }
  sleep 0.3
  [[ "$(field $TEST_ID A)" == *"stay put $RUN"* ]] || { fail "A holds: $(field $TEST_ID A)"; return; }
  ok
}

# A dictation begun in A, finished after the move: held, nothing pasted, and Paste into takes it to A.
held_then_back() {  # move (a command), reason in the log, the field it mustn't land in, its app id
  local move=$1 reason=$2 wrong=$3 wrong_id=$4 words="$5 $RUN"
  in_front "$TEST_APP" $TEST_ID A
  dictate "$words" 2.5
  sleep 0.8
  eval "$move"
  await "dictation: held for $TEST \($reason\)" 6 || { fail "not held: $(lately)"; return; }
  sleep 0.3
  [[ "$(field $TEST_ID A)" != *"$words"* ]] || { fail "pasted into A anyway"; return; }
  [[ "$(field $wrong_id $wrong)" != *"$words"* ]] || { fail "pasted where the cursor is now"; return; }
  mark
  zen pressCard
  await "dictation: pasted into $TEST \(brought back\)" 6 || { fail "Paste into didn't: $(lately)"; return; }
  sleep 0.4
  [[ "$(field $TEST_ID A)" == *"$words"* ]] || { fail "after Paste into, A holds: $(field $TEST_ID A)"; return; }
  [[ "$(field $wrong_id $wrong)" != *"$words"* ]] || { fail "Paste into pasted where the cursor was"; return; }
  ok
}
row_app() {
  ROW="switched app: held, then pasted back"
  # Builds before 1.0.19's last change didn't name the app in front.
  held_then_back "in_front '$OTHER_APP' $OTHER_ID B" "another app is in front(: $OTHER)?" B $OTHER_ID "switch app"
}
row_window() {
  ROW="switched window: held, then pasted back"
  held_then_back "tell $TEST_ID front field B" "another window is in front" B $TEST_ID "switch window"
}
row_field() {
  ROW="switched field: held, then pasted back"
  held_then_back "tell $TEST_ID focus field A2" "another field has the cursor" A2 $TEST_ID "switch field"
}

row_closed() {
  ROW="closed window: Copy only"
  local words="closed window $RUN"
  in_front "$TEST_APP" $TEST_ID B
  dictate "$words" 2.5
  sleep 0.8
  tell $TEST_ID close window B
  await "dictation: not pasted \(its window closed\)" 6 || { fail "not refused: $(lately)"; return; }
  sleep 0.3
  [[ "$(dump $TEST_ID)" != *"$words"* ]] || { fail "pasted somewhere"; return; }
  mark
  zen pressCard
  await "dictation: copied" 4 || { fail "Copy didn't: $(lately)"; return; }
  [[ "$(pbpaste)" == "$words" ]] || { fail "the clipboard holds: $(pbpaste | head -c 80)"; return; }
  ok
}

row_quit() {
  ROW="quit app: Copy only"
  local words="quit app $RUN"
  launch "$OTHER_APP" $OTHER_ID
  in_front "$OTHER_APP" $OTHER_ID A
  dictate "$words" 2.5
  sleep 0.8
  tell $OTHER_ID quit
  await "dictation: not pasted \($OTHER quit\)" 6 || { fail "not refused: $(lately)"; return; }
  sleep 0.3
  [[ "$(dump $TEST_ID)" != *"$words"* ]] || { fail "pasted into the other app"; return; }
  ok
}

row_password() {
  ROW="password field: not pasted, logged or kept"
  local words="secret words $RUN"
  in_front "$TEST_APP" $TEST_ID P
  dictate "$words" 1.2
  await "dictation: not pasted \(password field\)" 6 || { fail "not refused: $(lately)"; return; }
  sleep 0.3
  [[ -z "$(field $TEST_ID P)" ]] || { fail "the password field holds text"; return; }
  ! logged_words "$words" || { fail "the words are in zen.log"; return; }
  ! grep -qF -- "$words" "$HISTORY" 2>/dev/null || { fail "the words are in the dictation history"; return; }
  ok
}

row_terminal() {
  ROW="terminal: one line"
  in_front "$TEST_APP" $TEST_ID T
  dictate "echo terminal $RUN"$'\n'"echo two" 1.2
  await "dictation: pasted into $TEST\$" 6 || { fail "not pasted: $(lately)"; return; }
  logged "dictation: terminal line breaks made spaces" || { fail "no cleanup line"; return; }
  sleep 0.3
  local text="$(field $TEST_ID T)"
  [[ "$text" == *"echo terminal $RUN echo two"* && "$text" != *'\n'* ]] || { fail "T holds: $text"; return; }
  ok
}

# Zen must be a local build with the hooks: the dev dictate line says so.
mark
zen dictate text "" seconds 0
await "dev dictate: began" 3 || {
  echo "No answer: is a local build of PixelZen (./build.sh) running with ZenDevHooks on? Releases have no dev hooks."
  exit 1
}
FRONT_ID=$(lsappinfo info -only bundleid "$(lsappinfo front)" | sed -n 's/.*"CFBundleIdentifier"="\(.*\)".*/\1/p')
CLIPBOARD=$(pbpaste 2>/dev/null || true)
finish() {
  tell $TEST_ID quit 2>/dev/null || true
  tell $OTHER_ID quit 2>/dev/null || true
  print -rn -- "$CLIPBOARD" | pbcopy
  [[ -n "$FRONT_ID" ]] && open -b "$FRONT_ID" 2>/dev/null || true
  # Its words out of your dictation history again: lines dictated into the test apps go, the rest stay as they were.
  bun -e '
    const [file, ...apps] = process.argv.slice(1)
    const text = await Bun.file(file).text().catch(() => null)
    if (text == null) process.exit(0)
    const isTest = (line) => { try { return apps.includes(JSON.parse(line).app) } catch { return false } }
    const kept = text.split("\n").filter((line) => line !== "" && !isTest(line))
    await Bun.write(file, kept.map((line) => `${line}\n`).join(""))' "$HISTORY" "$TEST" "$OTHER" 2>/dev/null || true
}
trap finish EXIT

fresh() {  # both apps running, every window back and empty
  launch "$TEST_APP" $TEST_ID
  launch "$OTHER_APP" $OTHER_ID  # the quit row quits it
  tell $TEST_ID reset
  tell $OTHER_ID reset
  sleep 0.5
}

PASSED=0; RETRIED=0
for RUN in $(seq "$RUNS"); do
  echo "Run $RUN"
  fresh
  for row in row_stay row_app row_window row_field row_closed row_quit row_password row_terminal; do
    for try in 1 2 3; do
      INTERRUPTED=0
      wait_idle 3
      $row
      sleep 0.8  # the clipboard is put back 0.6 s after a paste
      (( INTERRUPTED )) || break
      (( RETRIED++ )) || true
      fresh
    done
    if (( INTERRUPTED )); then
      print -r -- "  ✘ $ROW: interrupted three times"
      FAILED=1
    fi
    (( FAILED )) && break
  done
  (( FAILED )) && break
  PASSED=$RUN
done
if (( FAILED )); then
  echo "✘ Failed in run $RUN ($PASSED before it passed)"
  exit 1
fi
echo "✔ All rows passed, $PASSED run(s) in a row ($RETRIED row(s) run again after another app came to the front)"
