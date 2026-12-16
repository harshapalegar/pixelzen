#!/bin/zsh
# Zen's own key presses don't count as yours (HandsOnWatch, docs/zen/FOUNDATION-PLAN.md §7), in the running PixelZen.
# Zen's keys go through the dev hook `control` (no AI used) into the test app of Scripts/context-test.sh; a key "of
# yours" is one this script sends itself (from another process, as a keyboard tool's would come):
#
#   watching            the watch is on (Accessibility is granted)
#   Zen's keys          Zen presses → and types " ok": when you last pressed something (dev hook `handsOn`) stays where
#                       it was, while Zen's last press and the system's count move to then
#   a key of yours      this script presses →: that's yours at once
#   a card              a confirm card comes up; Zen presses →, and Return still answers the card; then this script
#                       presses →, and Return goes to the app in front again
#
# Brings the test app in front, so it waits until the Mac has been idle for 30 s and stops if someone uses it. Puts back
# the app that was in front. Silent. Takes about 15 seconds.
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch), with Accessibility granted to it and to what runs this script (it sends keys).
# Usage: Scripts/hands-on-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build."
  exit 1
}
LOG="$HOME/.pixelzen/zen.log"
WORK="${TMPDIR:-/tmp}/zen-context-test"  # the test app, shared with context-test.sh
mkdir -p "$WORK"
APP="Zen Context Test"; APP_ID=com.pixelzen.context-test

BIN="$WORK/ZenDictationTest"
if [[ ! -x "$BIN" || Scripts/dictation-test-app.swift -nt "$BIN" ]]; then
  echo "→ Building the test app"
  swiftc -O Scripts/dictation-test-app.swift -o "$BIN" || exit 1
fi
mkdir -p "$WORK/$APP.app/Contents/MacOS"
cp "$BIN" "$WORK/$APP.app/Contents/MacOS/ZenDictationTest"
cat > "$WORK/$APP.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$APP</string>
  <key>CFBundleIdentifier</key><string>$APP_ID</string>
  <key>CFBundleExecutable</key><string>ZenDictationTest</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>ZenStayBehind</key><string>1</string>
</dict></plist>
PLIST
codesign -s - -f "$WORK/$APP.app" >/dev/null 2>&1 || true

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
front_id() { lsappinfo info -only bundleid "$(lsappinfo front)" | sed -n 's/.*"CFBundleIdentifier"="\(.*\)".*/\1/p'; }
control() {  # a ControlAction as JSON → its "OK in 0.1 s" line and what the brain would get back, on one line
  local out="$WORK/control.txt"
  rm -f "$out"
  post com.pixelzen.app.action action control json "$1" out "$out"
  for _ in {1..100}; do [[ -s "$out" ]] && break; sleep 0.1; done
  [[ -s "$out" ]] && tr '\n' ' ' < "$out" || print -r -- "(no result)"
}
hands() {  # the dev hook's line: "you 12.30 s ago · Zen 0.41 s ago · any press 0.40 s ago · watching"
  local out="$WORK/hands-on.txt"
  rm -f "$out"
  zen handsOn out "$out"
  for _ in {1..30}; do [[ -s "$out" ]] && break; sleep 0.1; done
  cat "$out" 2>/dev/null
}
ago() { local s=$(sed -n "s/.*$1 \([0-9.]*\) s ago.*/\1/p" <<< "$2"); print -r -- "${s:-0}"; }  # who, line → seconds
press_right() {  # → from this script: another process's key, as yours would be
  osascript -l JavaScript -e 'ObjC.import("CoreGraphics")
    for (const down of [true, false]) { $.CGEventPost(0, $.CGEventCreateKeyboardEvent(null, 124, down)); delay(0.03) }' \
    >/dev/null
}

mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
since() { tail -n +"$((START + 1))" "$LOG"; }
logged() { [[ -n "$(since | grep -E -- "$1")" ]]; }
await() {  # pattern [seconds]: a log line since the mark
  local tries=$(( ${2:-3} * 10 ))
  for _ in $(seq $tries); do logged "$1" && return 0; sleep 0.1; done
  return 1
}
lately() { since | grep -E "card:|dev confirm|dev escape" | tail -3 | sed 's/^\[[^]]*\] //' | tr '\n' ';'; }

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
# Someone is here: the pointer moved since the start (Zen's keys and this script's don't move it), or a key or click
# that's neither Zen's nor this script's came (the watch tells: `you` is newer than this script's last key).
typeset -F SECONDS
OWN_KEY_AT=0
pointer_seconds() {
  osascript -l JavaScript -e 'ObjC.import("CoreGraphics")
    Math.min(...[5, 6, 7, 27].map((type) => $.CGEventSourceSecondsSinceLastEventType(1, type)))'
}
stop_if_someone_is_here() {
  local you=$(ago you "$(hands)") pointer=$(pointer_seconds)
  local own=$(( OWN_KEY_AT > STARTED ? SECONDS - OWN_KEY_AT : SECONDS - STARTED + 30 ))
  (( pointer < SECONDS - STARTED - 0.5 || you < own - 1 )) || return 0
  echo "Someone is using the Mac: stopped"
  exit 1
}

FAILED=0
ok() { print -r -- "  ✔ $1"; }
fail() { print -r -- "  ✘ $1"; FAILED=1; }

for _ in {1..5}; do
  [[ -n "$(dump $APP_ID)" ]] && break
  open -g "$WORK/$APP.app" 2>/dev/null || true
  for _ in {1..10}; do [[ -n "$(dump $APP_ID)" ]] && break; sleep 0.2; done
done
[[ -n "$(dump $APP_ID)" ]] || { echo "✘ $APP didn't start"; exit 1; }
[[ "$(control '{"name":"cursor_position"}')" == OK* ]] || {
  echo "No answer: is a local build of PixelZen (./build.sh) running with ZenDevHooks on? Releases have no dev hooks."
  exit 1
}
wait_idle 30 || { echo "The Mac is in use: try again when it's free"; exit 1; }
STARTED=$SECONDS
FRONT=$(front_id)
CARD=0
restore() {
  (( CARD )) && zen escape  # a card still up goes, unanswered
  tell $APP_ID quit
  [[ -n "$FRONT" ]] && open -b "$FRONT" 2>/dev/null
}
trap restore EXIT

tell $APP_ID reset
tell $APP_ID title window A title "Hands on"
tell $APP_ID fill field A text "hands on"
open "$WORK/$APP.app"
for _ in {1..20}; do [[ "$(front_id)" == "$APP_ID" ]] && break; sleep 0.1; done
tell $APP_ID front field A
sleep 0.3
control '{"name":"ui_elements"}' >/dev/null  # a look first, as a model takes one

echo "→ Watching"
LINE=$(hands)
[[ "$LINE" == *"· watching"* ]] && ok "$LINE" || { fail "not watching: \"$LINE\""; exit 1; }

echo "→ Zen's keys"
YOU=$(ago you "$LINE")
(( YOU >= 20 )) || { fail "you pressed something $YOU s ago, before anything was sent"; exit 1; }
RESULT=$(control '{"name":"key","text":"right"}')
[[ "$RESULT" == OK* ]] && ok "→: ${RESULT#*s }" || fail "→: $RESULT"
RESULT=$(control '{"name":"type","text":" ok"}')
[[ "$RESULT" == OK* ]] && ok "\" ok\": ${RESULT#*s }" || fail "\" ok\": $RESULT"
LINE=$(hands)
YOU_NOW=$(ago you "$LINE") ZEN=$(ago Zen "$LINE") ANY=$(ago "any press" "$LINE")
(( ZEN < 3 && ANY < 3 )) && ok "Zen's and the system's: $ZEN s and $ANY s ago" ||
  fail "Zen's keys went unseen: $LINE"
(( YOU_NOW >= YOU )) && ok "yours: still $YOU_NOW s ago" || fail "Zen's keys counted as yours: $LINE"
[[ "$(dump $APP_ID)" == *"A=hands on ok"* || "$(dump $APP_ID)" == *" ok"* ]] && ok "the field holds \" ok\"" ||
  fail "the field holds $(dump $APP_ID | tr '\n' ' ')"
stop_if_someone_is_here

echo "→ A key of yours"
press_right
OWN_KEY_AT=$SECONDS
sleep 0.2
LINE=$(hands)
YOU=$(ago you "$LINE")
(( YOU < 2 )) && ok "yours: $YOU s ago" || fail "a key from another process wasn't yours: $LINE"

echo "→ A card"
sleep 1.5  # yours before the card, by more than a moment
mark
zen confirm question "Allow the hands-on test's step?"
CARD=1
await "card: Return answers it" 3 && ok "Return answers it" || { fail "Return didn't answer the card at first: $(lately)"; exit 1; }
RESULT=$(control '{"name":"key","text":"right"}')
[[ "$RESULT" == OK* ]] || fail "Zen's →: $RESULT"
sleep 1  # the card's Return is looked at every 0.15 s
! logged "card: Return goes to the app in front" && ok "after Zen's →, Return still answers it" ||
  fail "Zen's → took Return from the card: $(lately)"
stop_if_someone_is_here
press_right
OWN_KEY_AT=$SECONDS
await "card: Return goes to the app in front" 3 && ok "after your →, Return goes to the app in front" ||
  fail "your → left Return with the card: $(lately)"
zen escape  # Esc skips the card
await "dev escape" 3 && CARD=0 || fail "the card didn't go: $(lately)"

(( FAILED )) && { echo "hands on: FAILED"; exit 1; }
echo "hands on: all passed"
