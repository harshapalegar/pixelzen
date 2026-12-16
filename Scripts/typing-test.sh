#!/bin/zsh
# Checks where Zen's own typing goes (docs/zen/FOUNDATION-PLAN.md §7), in the running PixelZen: nothing is typed into a
# window that closed under it, or after the Mac moved to another Space, and typing stops partway when either happens;
# a window its own step closed (⌘W, Save) doesn't count; an app that launches slowly is waited for, window and all; a
# confirm card left open while another app comes to the front no longer takes Return.
# The control actions go through the dev hook `control` (Scripts/control-test.sh), as the brain's would. What's typed
# into is the small app Scripts/dictation-test-app.swift, built here as "Zen Typing Test", and as "Zen Slow Start",
# which takes 3 s to launch and 3 s more to show its windows. It says what its fields hold, so this script needs no
# Accessibility of its own.
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch), with Accessibility granted. While it runs it takes the keyboard focus (don't type), and twice puts a
# test window in full screen, which moves the Mac to its Space and back.
# Usage: Scripts/typing-test.sh [runs]   (default 1; it stops at the first run with a failing row)
set -euo pipefail
cd "$(dirname "$0")/.."
RUNS="${1:-1}"
LOG="$HOME/.pixelzen/zen.log"
WORK="${TMPDIR:-/tmp}/zen-typing-test"
mkdir -p "$WORK"
TEST="Zen Typing Test"; TEST_ID=com.pixelzen.typing-test
OTHER="Zen Typing Other"; OTHER_ID=com.pixelzen.typing-other
SLOW="Zen Slow Start"; SLOW_ID=com.pixelzen.typing-slow

# The test app: built once, and again when its source changes.
BIN="$WORK/ZenTypingTest"
if [[ ! -x "$BIN" || Scripts/dictation-test-app.swift -nt "$BIN" ]]; then
  echo "→ Building the test app"
  swiftc -O Scripts/dictation-test-app.swift -o "$BIN"
fi
bundle() {  # name, bundle id, extra Info.plist keys
  local app="$WORK/$1.app"
  mkdir -p "$app/Contents/MacOS"
  cp "$BIN" "$app/Contents/MacOS/ZenTypingTest"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$1</string>
  <key>CFBundleIdentifier</key><string>$2</string>
  <key>CFBundleExecutable</key><string>ZenTypingTest</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  $3
</dict></plist>
PLIST
  codesign -s - -f "$app" >/dev/null 2>&1 || true
}
bundle "$TEST" $TEST_ID ""
bundle "$OTHER" $OTHER_ID ""
bundle "$SLOW" $SLOW_ID "<key>ZenStartDelay</key><string>3</string><key>ZenWindowDelay</key><string>3</string>"
TEST_APP="$WORK/$TEST.app"
OTHER_APP="$WORK/$OTHER.app"
SLOW_APP="$WORK/$SLOW.app"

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

# A control action in the app, as the brain would send it: its "OK in … s" or "ERROR in … s" line, then its text.
control() { Scripts/control-test.sh "$1" "$WORK/result.txt" 2>&1 || true; }
look() { control "{\"name\":\"ui_elements\",\"app\":\"$TEST\"}" >/dev/null; }

mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
since() { tail -n +"$((START + 1))" "$LOG"; }
logged() { [[ -n "$(since | grep -E -- "$1")" ]]; }
await() {  # pattern [seconds]: a log line since the mark
  local tries=$(( ${2:-8} * 10 ))
  for _ in $(seq $tries); do logged "$1" && return 0; sleep 0.1; done
  return 1
}
lately() { since | grep -E "card:|dev confirm|dev escape|control " | tail -3 | sed 's/^\[[^]]*\] //' | tr '\n' ';'; }

# Someone using the Mac decides what's in front, not this script: each row waits until there's been no key or click
# for a few seconds, and a row that someone's press got in the way of runs again. Seconds since your last key or click,
# as Zen reads them (the HID idle time counts Zen's own typing, and the pointer moving).
idle_seconds() {
  osascript -l JavaScript -e 'ObjC.import("CoreGraphics")
    Math.floor(Math.min(...[10, 1, 3, 25].map((type) => $.CGEventSourceSecondsSinceLastEventType(1, type))))'
}
wait_idle() {
  local said=0
  while (( $(idle_seconds) < ${1:-3} )); do
    (( said )) || print -r -- "  … waiting until the Mac is idle"
    said=1
    sleep 1
  done
}
ROW_STARTED=0
row_start() { ROW="$1"; ROW_STARTED=$(date +%s); }
# Whether a key or a click came since the row began: a refusal then may have been for that.
pressed() { (( $(idle_seconds) < $(date +%s) - ROW_STARTED )); }

ROW=""; FAILED=0; INTERRUPTED=0
ok() { print -r -- "  ✔ $ROW${1:+: $1}"; }
fail() {
  if pressed; then
    print -r -- "  ↻ $ROW: $1; a key or a click came while it ran (someone using the Mac?), so once more"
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
launch() {  # app, bundle id: running, and answering
  for _ in {1..5}; do
    [[ -n "$(dump $2)" ]] && return 0
    open "$1" 2>/dev/null || true
    for _ in {1..20}; do [[ -n "$(dump $2)" ]] && return 0; sleep 0.2; done
  done
  echo "✘ $1 didn't start"; exit 1
}
quit_app() {  # bundle id: not running
  tell $1 quit 2>/dev/null || true
  for _ in {1..30}; do
    [[ -z "$(lsappinfo find bundleid=$1 2>/dev/null)" ]] && return 0
    sleep 0.2
  done
}
# Running, every window back and empty, A in front with B right behind it (the cursor in B's field too), and Zen has
# looked at it: a model looks before it types, and what it saw before (another row's windows) is gone.
fresh() {
  launch "$TEST_APP" $TEST_ID
  tell $TEST_ID reset
  sleep 0.4
  in_front "$TEST_APP" $TEST_ID B
  tell $TEST_ID front field A
  sleep 0.4
  look
}
# Out of full screen again, and the Space it made gone: the window comes back to the desktop it was on.
leave_full_screen() { tell $TEST_ID fullscreen window B; sleep 2; }

row_closed() {
  row_start "a window closed under it: no keys"
  fresh
  tell $TEST_ID close window A  # B comes to the front: keys would go there
  sleep 0.5
  local result="$(control '{"name":"type","text":"zen closed"}')"
  [[ "$result" == ERROR* && "$result" == *"No keys were sent. The window you were working in (in $TEST) is gone"* ]] ||
    { fail "not refused: $(print -r -- "$result" | tr '\n' ' ' | head -c 300)"; return; }
  [[ "$(dump $TEST_ID)" != *"zen closed"* ]] || { fail "typed anyway"; return; }
  ok
}

row_own_close() {
  row_start "a window its own ⌘W closed: the next one takes the keys"
  fresh
  local closed="$(control '{"name":"key","text":"cmd+w"}')"
  [[ "$closed" == OK* ]] || { fail "⌘W: $(print -r -- "$closed" | head -c 200)"; return; }
  sleep 0.3
  local result="$(control '{"name":"type","text":"zen own close"}')"
  [[ "$result" == OK* ]] || { fail "refused: $(print -r -- "$result" | tr '\n' ' ' | head -c 300)"; return; }
  sleep 0.3
  [[ "$(field $TEST_ID B)" == *"zen own close"* ]] || { fail "not in B, behind it: $(dump $TEST_ID | tr '\n' ' ')"; return; }
  ok
}

row_space() {
  row_start "the Mac moved to another Space: no keys"
  fresh
  tell $TEST_ID fullscreen window B  # its own Space, and the Mac goes there
  sleep 2
  local result="$(control '{"name":"type","text":"zen space"}')"
  leave_full_screen
  [[ "$result" == ERROR* && "$result" == *"No keys were sent. The Mac moved to another Space"* ]] ||
    { fail "not refused: $(print -r -- "$result" | tr '\n' ' ' | head -c 300)"; return; }
  [[ "$(dump $TEST_ID)" != *"zen space"* ]] || { fail "typed anyway"; return; }
  ok
}

long_text() { printf 'zen line %s ' {1..800}; }  # about 10,000 characters: seconds of typing

row_space_typing() {
  row_start "the Mac moved to another Space while typing: it stops"
  fresh
  local text="$(long_text)"
  control "{\"name\":\"type\",\"text\":\"$text\"}" > "$WORK/typing.txt" &
  local typing=$!
  sleep 0.6
  tell $TEST_ID fullscreen window B
  wait $typing || true
  local result="$(cat "$WORK/typing.txt")"
  sleep 1.5
  local inA="$(field $TEST_ID A)" inB="$(field $TEST_ID B)"
  leave_full_screen
  [[ "$result" == ERROR* && "$result" == *"Stopped after typing"* ]] ||
    { fail "not stopped: $(print -r -- "$result" | tr '\n' ' ' | head -c 300)"; return; }
  [[ -n "$inA" && ${#inA} -lt ${#text} ]] || { fail "A holds ${#inA} of ${#text} characters"; return; }
  (( ${#inB} <= 40 )) || { fail "${#inB} characters went on into B"; return; }
  ok "$(print -r -- "$result" | sed -n 2p | sed 's/:.*//') (${#inB} characters reached B first)"
}

row_closed_typing() {
  row_start "its window closed while typing: it stops"
  fresh
  local text="$(long_text)"
  control "{\"name\":\"type\",\"text\":\"$text\"}" > "$WORK/typing.txt" &
  local typing=$!
  sleep 0.6
  tell $TEST_ID close window A
  wait $typing || true
  local result="$(cat "$WORK/typing.txt")"
  sleep 0.3
  local inB="$(field $TEST_ID B)"
  [[ "$result" == ERROR* && "$result" == *"Stopped after typing"* ]] ||
    { fail "not stopped: $(print -r -- "$result" | tr '\n' ' ' | head -c 300)"; return; }
  (( ${#inB} <= 40 )) || { fail "${#inB} characters went on into B"; return; }
  ok "${#inB} characters reached B first"
}

row_slow() {
  row_start "an app that launches slowly: waited for, window and all"
  quit_app $SLOW_ID
  in_front "$TEST_APP" $TEST_ID A
  local result="$(control "{\"name\":\"open_application\",\"app\":\"$SLOW_APP\"}")"
  [[ "$result" == OK* && "$result" == *"Opened"* ]] || { fail "open: $(print -r -- "$result" | tr '\n' ' ' | head -c 300)"; return; }
  local typed="$(control '{"name":"type","text":"zen slow"}')"
  sleep 0.3
  local inSlow="$(field $SLOW_ID A)"
  quit_app $SLOW_ID
  [[ "$typed" == OK* ]] || { fail "type: $(print -r -- "$typed" | tr '\n' ' ' | head -c 300)"; return; }
  [[ "$inSlow" == *"zen slow"* ]] || { fail "its field holds \"$inSlow\"; the test app's: $(field $TEST_ID A)"; return; }
  ok "$(print -r -- "$result" | sed -n 2p)"
}

row_card() {
  row_start "a card left open while another app comes forward: Return goes to that app"
  launch "$TEST_APP" $TEST_ID
  launch "$OTHER_APP" $OTHER_ID
  in_front "$OTHER_APP" $OTHER_ID A
  mark
  zen confirm question "Allow the typing test's step?"
  await "card: Return answers it" 3 || { fail "Return didn't answer the card at first: $(lately)"; zen escape; return; }
  sleep 1  # and goes on answering it while nothing moves
  ! logged "card: Return goes to the app in front" || { fail "Return let go of the card by itself: $(lately)"; zen escape; return; }
  open "$TEST_APP"  # it comes to the front by itself: no key, no click
  await "card: Return goes to the app in front" 3 || { fail "Return still answers it: $(lately)"; zen escape; return; }
  zen escape  # Esc skips the card
  await "dev escape" 3 || { fail "the card didn't go: $(lately)"; return; }
  ok
}

# Zen must be a local build with the hooks: a control action answers.
[[ "$(control '{"name":"cursor_position"}')" == OK* ]] || {
  echo "No answer: is a local build of PixelZen (./build.sh) running with ZenDevHooks on? Releases have no dev hooks."
  exit 1
}
FRONT_ID=$(lsappinfo info -only bundleid "$(lsappinfo front)" | sed -n 's/.*"CFBundleIdentifier"="\(.*\)".*/\1/p')
finish() {
  tell $TEST_ID quit 2>/dev/null || true
  tell $SLOW_ID quit 2>/dev/null || true
  tell $OTHER_ID quit 2>/dev/null || true
  [[ -n "$FRONT_ID" ]] && open -b "$FRONT_ID" 2>/dev/null || true
}
trap finish EXIT

PASSED=0; RETRIED=0
for RUN in $(seq "$RUNS"); do
  echo "Run $RUN"
  for row in row_closed row_own_close row_space row_space_typing row_closed_typing row_slow row_card; do
    for try in 1 2 3; do
      INTERRUPTED=0
      wait_idle 3
      $row
      (( INTERRUPTED )) || break
      (( RETRIED++ )) || true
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
echo "✔ All rows passed, $PASSED run(s) in a row ($RETRIED row(s) run again after a key or a click)"
