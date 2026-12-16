#!/bin/zsh
# Checks what a request tells the engine about the screen (docs/zen/FOUNDATION-PLAN.md §10), in the running PixelZen.
# The dev hook `contextPack` reads an app as a spoken request would and writes the note the engine gets. The app read
# is Scripts/dictation-test-app.swift, built here as "Zen Context Test" and told what to show: a window title, the file
# it shows, a field's text, a selection, a password field. A copy whose bundle id is a password manager's
# ("com.1password.…") must give only its name.
# A request reads the app in front, so each check brings the test app in front: the script waits until the Mac has
# been idle for 30 s, stops if someone uses it, and puts back the app that was in front. A locked Mac has nothing in
# front (requests then carry no note at all), so it needs the Mac unlocked.
#
#   --browsers: also reads each browser you have open, brought in front as it is (no tab opened or closed). Only
#   whether it gave an address is shown.
#   --live [N]: also asks Zen N spoken questions about the test app (default 6, at most 6), each once with the note
#   and once without it (the dev hook `screenNote`), each in a new conversation, in silent mode (replies shown, not
#   spoken), and sets their latency, steps and screenshots side by side (Scripts/latency-report.sh reads them too).
#   That uses a little of your plan, and waits until the Mac has been idle for a minute. Stopped, the question under
#   way is stopped too (Esc). What a model copies to read the selection without the note leaves the clipboard
#   afterwards. A task a question starts (a model without the note took "my flights" for the user's own and searched
#   their mail) is stopped at once and counts against the answer. --from M: from question M on (a run that was stopped).
#
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch), with Accessibility granted.
# Usage: Scripts/context-test.sh [--browsers] [--live [N]]
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
CONFIG="$HOME/.pixelzen/config.json"
WORK="${TMPDIR:-/tmp}/zen-context-test"
LIVE=0; BROWSERS=0; FROM=1
while (( $# )); do
  case "$1" in
    --browsers) BROWSERS=1 ;;
    --live) LIVE=6; [[ "${2:-}" == <-> ]] && { LIVE=$2; shift; } ;;
    --from) FROM=${2:-1}; shift ;;
    *) echo "Usage: Scripts/context-test.sh [--browsers] [--live [N] [--from M]]"; exit 1 ;;
  esac
  shift
done
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
ioreg -n Root -d1 -a 2>/dev/null | grep -A1 CGSSessionScreenIsLocked | grep -q "<true/>" && {
  echo "The Mac is locked: nothing is in front to read. Unlock it and run again."
  exit 1
}
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build."
  exit 1
}
mkdir -p "$WORK"
APP="Zen Context Test"; APP_ID=com.pixelzen.context-test
VAULT="Zen Context Vault"; VAULT_ID=com.1password.zen-context-test

BIN="$WORK/ZenDictationTest"
if [[ ! -x "$BIN" || Scripts/dictation-test-app.swift -nt "$BIN" ]]; then
  echo "→ Building the test app"
  swiftc -O Scripts/dictation-test-app.swift -o "$BIN" || exit 1
fi
bundle() {  # name, bundle id: an app that doesn't come in front by itself when it starts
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
  <key>ZenStayBehind</key><string>1</string>
</dict></plist>
PLIST
  codesign -s - -f "$app" >/dev/null 2>&1 || true
}
bundle "$APP" $APP_ID
bundle "$VAULT" $VAULT_ID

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
tell() { local id=$1; shift; post "com.pixelzen.dictation-test.$id" do "$@"; sleep 0.15; }
dump() {  # bundle id → its "field=text" lines (it's running and answering)
  local out="$WORK/dump-$1.txt"
  rm -f "$out"
  tell $1 dump out "$out"
  for _ in {1..30}; do [[ -s "$out" ]] && break; sleep 0.1; done
  [[ -s "$out" ]] && cat "$out"
}
launch() {  # app, bundle id: running (behind), and answering
  for _ in {1..5}; do
    [[ -n "$(dump $2)" ]] && return 0
    open -g "$WORK/$1.app" 2>/dev/null || true
    for _ in {1..10}; do [[ -n "$(dump $2)" ]] && return 0; sleep 0.2; done
  done
  echo "✘ $1 didn't start"; exit 1
}
front_id() { lsappinfo info -only bundleid "$(lsappinfo front)" | sed -n 's/.*"CFBundleIdentifier"="\(.*\)".*/\1/p'; }
in_front() {  # app, bundle id, field: the app in front with the cursor in that field (`open` brings it forward)
  open "$WORK/$1.app"
  for _ in {1..20}; do [[ "$(front_id)" == "$2" ]] && break; sleep 0.1; done
  tell $2 front field $3
}

# Someone using the Mac decides what's in front, not this script.
idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
wait_idle() {  # seconds of no key or click, waited for up to 10 minutes
  local said=0
  for _ in {1..120}; do
    (( $(idle_seconds) >= $1 )) && return 0
    (( said )) || print -r -- "  … waiting until the Mac has been idle for $1 s"
    said=1
    sleep 5
  done
  return 1
}
typeset -F SECONDS
someone_is_here() { (( $(idle_seconds) + 1 < SECONDS - STARTED )); }
# While Zen answers a live question it may press keys itself (⌘C, to read a selection without the note), and the HID
# idle time counts those: only the pointer (moved, clicked, scrolled) means someone then. That stop at 03:03 on
# 6 December was Zen's own ⌘C.
pointer_seconds() {
  osascript -l JavaScript -e 'ObjC.import("CoreGraphics")
    Math.min(...[5, 6, 1, 3, 25, 22].map((type) => $.CGEventSourceSecondsSinceLastEventType(1, type)))'
}
someone_moved() { (( $(pointer_seconds) + 0.5 < SECONDS - ASKED )); }
is_locked() { ioreg -n Root -d1 -a 2>/dev/null | grep -A1 CGSSessionScreenIsLocked | grep -q "<true/>"; }
FRONT=$(front_id)
SILENT=""; ASKING=0; KEPT=""; STARTED_TASKS=()
restore() {
  # A live question still under way is stopped first: once silent mode was put back, its answer was said aloud.
  if (( ASKING )); then
    zen escape
    for _ in {1..20}; do state_idle && break; sleep 0.25; done
  fi
  for job in $STARTED_TASKS; do zen pressTask job $job button stop; done
  (( ${#STARTED_TASKS} )) && sleep 2  # a stopped task's last word is shown, not said
  zen screenNote on 1
  [[ -n "$SILENT" ]] && zen setConfig json "{\"isSilentMode\": $SILENT}"
  # Without the note, a model may copy to read the selection: what it left on the clipboard goes, what someone
  # copied meanwhile stays.
  if [[ -n "$KEPT" ]]; then
    [[ "$(osascript -l JavaScript Scripts/clipboard.js touched "$KEPT" "${TEXT:-}")" == "by the test" ]] &&
      osascript -l JavaScript Scripts/clipboard.js putBack "$KEPT" >/dev/null
    rm -rf "$KEPT"
  fi
  tell $APP_ID quit; tell $VAULT_ID quit
  [[ -n "$FRONT" ]] && open -b "$FRONT" 2>/dev/null
  rm -f "$NOTE"
}
stop_if_someone_is_here() {
  is_locked && { echo "The Mac is locked: stopped (unlock it and run again)"; exit 1; }
  someone_is_here || return 0
  echo "Someone is using the Mac: stopped"
  exit 1
}

NOTE="$WORK/note.txt"
read_pack() {  # app name → the note a request would carry, in $NOTE (its last line: the read's time)
  local out="$WORK/pack.txt"
  rm -f "$out" "$NOTE"
  zen contextPack app "$1" out "$out"
  for _ in {1..40}; do [[ -s "$out" ]] && break; sleep 0.1; done
  if [[ -s "$out" ]]; then mv "$out" "$NOTE"; else print -r -- "(nothing written)" > "$NOTE"; fi
}
has() { grep -qF -- "$1" "$NOTE"; }
read_ms() { sed -n 's/^(read in \([0-9]*\) ms)$/\1/p' "$NOTE"; }

FAILED=0; SLOWEST=0
row() { stop_if_someone_is_here; ROW="$1"; ROW_FAILS=(); }
expect() { has "$1" || ROW_FAILS+=("no ${(qq)1}"); }
reject() { has "$1" && ROW_FAILS+=("has ${(qq)1}"); }
done_row() {
  local ms=$(read_ms)
  [[ -n "$ms" ]] && (( ms > SLOWEST )) && SLOWEST=$ms
  if (( ${#ROW_FAILS} == 0 )); then
    print -r -- "  ✔ $ROW (${ms:-?} ms)"
  else
    print -r -- "  ✘ $ROW: ${(j:; :)ROW_FAILS}"
    sed 's/^/      /' "$NOTE"
    FAILED=1
  fi
}

launch "$APP" $APP_ID
launch "$VAULT" $VAULT_ID
trap restore EXIT
echo "→ Reading the test app in front"
wait_idle 30 || { echo "The Mac is in use: try again when it's free"; exit 1; }
STARTED=$SECONDS
tell $APP_ID reset
DOC="$WORK/Lisbon trip.txt"
print -r -- "Flights land at 9:40 on Friday." > "$DOC"

row "window title"
tell $APP_ID title window A title "Trip notes – Lisbon"
in_front "$APP" $APP_ID A
read_pack "$APP"
expect "App: $APP"
expect 'Window: "Trip notes – Lisbon"'
done_row

row "the file the window shows"
tell $APP_ID document window A path "$DOC"
read_pack "$APP"
expect "Path: "
expect "/Lisbon trip.txt"
done_row

row "the field's text"
TEXT="Flights land at 9:40 on Friday. The hotel is near Rossio."
tell $APP_ID fill field A text "$TEXT"
tell $APP_ID select field A from ${#TEXT} length 0
read_pack "$APP"
expect "Cursor in: text area, holding \"$TEXT\""
reject "Selected:"
done_row

row "the selection"
tell $APP_ID select field A from 32 length 9
read_pack "$APP"
expect 'Selected: "The hotel"'
done_row

row "a long text, cut around the cursor"
LONG="$(printf 'filler %.0s' {1..300})MARKER $(printf 'tail %.0s' {1..300})"
tell $APP_ID fill field A text "$LONG"
tell $APP_ID select field A from 2103 length 0
read_pack "$APP"
HOLDING=$(sed -n 's/^Cursor in: text area, holding "\(.*\)"]*$/\1/p' "$NOTE")
[[ "$HOLDING" == …*MARKER*… ]] || ROW_FAILS+=("not cut around MARKER")
(( ${#HOLDING} <= 1202 )) || ROW_FAILS+=("${#HOLDING} characters held")
done_row

row "a text field"
tell $APP_ID fill field A2 text "zen.example/search"
tell $APP_ID select field A2 from 18 length 0
read_pack "$APP"
expect 'Cursor in: text field, holding "zen.example/search"'
done_row

row "an empty field in another window"
tell $APP_ID fill field B text ""
in_front "$APP" $APP_ID B
read_pack "$APP"
expect 'Window: "Zen Context Test B"'
expect "Cursor in: text area, empty"
done_row

row "a password field: never read"
tell $APP_ID fill field P text "hunter2-zen"
in_front "$APP" $APP_ID P
read_pack "$APP"
expect "Cursor in: a password field (not read)"
reject "hunter2"
done_row

row "a field named for what it is"
tell $APP_ID fill field T text "ls -la"
in_front "$APP" $APP_ID T
tell $APP_ID select field T from 6 length 0
read_pack "$APP"
expect 'Cursor in: text area "Terminal 1, zsh", holding "ls -la"'
done_row

row "a password manager: only its name"
tell $VAULT_ID reset
tell $VAULT_ID title window A title "Bank login"
tell $VAULT_ID fill field A text "the vault's notes"
in_front "$VAULT" $VAULT_ID A
tell $VAULT_ID select field A from 3 length 5
read_pack "$VAULT"
expect "App: $VAULT]"
reject "Window:"
reject "vault's notes"
done_row
tell $VAULT_ID quit

(( SLOWEST <= 150 )) && print -r -- "  ✔ every read took 150 ms or less (slowest ${SLOWEST} ms)" || {
  print -r -- "  ✘ a read took ${SLOWEST} ms"; FAILED=1; }

if (( BROWSERS )); then
  echo "→ Browsers you have open, each brought in front as it is"
  for browser id in Safari com.apple.Safari "Google Chrome" com.google.Chrome Arc company.thebrowser.Browser \
    Firefox org.mozilla.firefox; do
    pgrep -xq "$browser" || continue
    stop_if_someone_is_here
    open -b $id
    for _ in {1..20}; do [[ "$(front_id)" == "$id" ]] && break; sleep 0.1; done
    sleep 0.5
    read_pack "$browser"
    if has "Address: "; then
      print -r -- "  ✔ $browser: an address read ($(sed -n 's/^Address: \([a-z]*\):.*/\1/p' "$NOTE" | head -1), $(read_ms) ms)"
    elif has "Window: "; then
      print -r -- "  ✘ $browser: a window, no address ($(read_ms) ms)"
      FAILED=1
    else
      print -r -- "  · $browser: no window ($(read_ms) ms)"
    fi
    rm -f "$NOTE"
  done
fi

if (( LIVE == 0 )); then
  (( FAILED )) && { echo "FAILED"; exit 1; }
  echo "PASSED"; exit 0
fi

# ── Live: the same questions with the note and without ──────────────────────────────────────────────────────────────
echo "→ Live: $LIVE questions, each with the note and without"
wait_idle 60 || { echo "The Mac is in use: no live run"; exit 1; }
zen state; sleep 0.4
grep "dev state:" "$LOG" | tail -1 | grep -q " tasks=0 " ||
  { echo "A task is running: no live run (a question's own task is told apart from none)"; exit 1; }
[[ "$(osascript -l JavaScript Scripts/clipboard.js secret "$WORK")" == "no" ]] ||
  { echo "The clipboard holds a password: no live run (try again once it's cleared)"; exit 1; }
STARTED=$SECONDS
SILENT=$(python3 -I -c 'import json, sys; print("true" if json.load(open(sys.argv[1])).get("isSilentMode") else "false")' \
  "$CONFIG" 2>/dev/null || echo false)
KEPT="$(mktemp -d -t zen-clipboard)"
osascript -l JavaScript Scripts/clipboard.js keep "$KEPT" >/dev/null
zen setConfig json '{"isSilentMode": true}'

mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
since() { tail -n +"$((START + 1))" "$LOG"; }
state_idle() {
  zen state; sleep 0.4
  grep "dev state:" "$LOG" | tail -1 | grep -q "state=idle task=idle"
}
QUESTIONS=(
  "What's the name of the window I'm in?|Lisbon"
  "Is there a spelling mistake in what I wrote here?|emember"
  "How many words have I selected?|seven|7"
  "Which file is this window showing?|Lisbon trip"
  "What time do the flights here land?|9:40"
  "Where does the tram here start?|Martim Moniz"
)
(( LIVE > ${#QUESTIONS} )) && LIVE=${#QUESTIONS}
TEXT="Flights land at 9:40 on Friday. The hotel is near Rossio, and the tram 28 starts at Martim Moniz. Rememeber to book the Belém tour."
RESULTS=()
# A model without the note may take "my flights" for the user's own and start a task that searches their mail (6
# December: "Flight arrival times", 15 steps in Gmail and Calendar, then said aloud once silent mode was back). Any task
# a question starts is stopped at once, and counts against the answer.
stop_new_tasks() {
  local job
  for job in $(since | sed -n 's/.*\] brain: task \(t[0-9a-f]*\) ".*" started.*/\1/p'); do
    (( ${STARTED_TASKS[(Ie)$job]} )) && continue
    STARTED_TASKS+=($job)
    zen pressTask job $job button stop
    print -r -- "      ✘ it started a task ($job): stopped at once"
  done
}
ask() {  # question, expected (a|b), with the note: 1 or 0
  local question=$1 expected=$2 on=$3
  someone_is_here && return 2  # a key or the pointer since the last answer
  zen newConversation; sleep 3
  zen screenNote on $on
  # The test app in front as you'd have it: its window, its text, "the tram 28 starts at Martim Moniz" selected.
  tell $APP_ID reset
  tell $APP_ID title window A title "Trip notes – Lisbon"
  tell $APP_ID document window A path "$DOC"
  tell $APP_ID fill field A text "$TEXT"
  in_front "$APP" $APP_ID A
  tell $APP_ID select field A from 62 length 34
  sleep 0.5
  mark
  ASKING=1; ASKED=$SECONDS
  zen talk; sleep 1.2
  zen heard text "$question"
  local turn="" reply=""
  for _ in {1..120}; do
    turn=$(since | grep -E "\] turn [0-9]+ \[" | tail -1)
    stop_new_tasks
    [[ -n "$turn" ]] && break
    someone_moved && return 2
    sleep 0.5
  done
  reply=$(since | grep -E "\] reply( \(|:)" | tail -1 | sed 's/^\[[^]]*\] reply[^:]*: //')
  local context=$(since | grep -E "\] context: " | head -1 | sed 's/^\[[^]]*\] context: //')
  stop_new_tasks
  local right="✘"
  print -r -- "$reply" | grep -qiE "$expected" && right="✔"
  since | grep -qE '\] brain: task t[0-9a-f]+ ".*" started' && right="✘"
  local summary=${turn#*]: }
  print -r -- "  $right [$( (( on )) && echo "note" || echo "none")] $question → ${reply:0:100}"
  print -r -- "      ${summary:-no turn line}${context:+ · read: $context}"
  RESULTS+=("$on|$right|$summary")
  for _ in {1..40}; do stop_new_tasks; state_idle && break; someone_moved && return 2; sleep 0.5; done
  ASKING=0; STARTED=$SECONDS
  return 0
}
for i in {$FROM..$LIVE}; do
  entry=${QUESTIONS[$i]}
  question=${entry%%|*}; expected=${entry#*|}
  # Half the questions go first with the note, half without.
  order=(1 0); (( i % 2 == 0 )) && order=(0 1)
  for on in $order; do
    ask "$question" "$expected" $on
    (( $? == 2 )) && { echo "Someone is using the Mac: stopped"; exit 1; }
  done
done

echo
echo "→ With the note and without (these runs only)"
python3 -I - "${RESULTS[@]}" <<'PY'
import sys, statistics
rows = [r.split("|", 2) for r in sys.argv[1:]]
for on, label in (("1", "with the note"), ("0", "without")):
    group = [r for r in rows if r[0] == on]
    if not group:
        continue
    values = []
    for _, right, summary in group:
        v = {}
        for part in summary.split(" · "):
            name, _, value = part.rpartition(" ")
            try:
                v[name] = float(value)
            except ValueError:
                pass
        values.append((right, v))
    totals = [v.get("total", v.get("reply", 0)) for _, v in values]
    steps = [v.get("steps", 0) for _, v in values]
    shots = [v.get("screenshots", 0) for _, v in values]
    right = sum(1 for r, _ in values if r == "✔")
    print(f"  {label}: {right}/{len(values)} right · total median {statistics.median(totals):.2f} s"
          f" · steps {statistics.mean(steps):.1f} · screenshots {statistics.mean(shots):.2f} per turn")
PY
(( FAILED )) && { echo "FAILED (reads)"; exit 1; }
echo "PASSED (reads)"
