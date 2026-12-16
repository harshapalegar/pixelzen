#!/bin/zsh
# What the clipboard held comes back after Zen copies something only to read it (ClipboardKeep), in the running
# PixelZen. The brain's controls run through the dev hook `control` (no AI used), on the test app of
# Scripts/context-test.sh with "the tram 28 starts at Martim Moniz" selected, and an image on the clipboard:
#
#   a copy to read         read_clipboard says there's no text, ⌘C, read_clipboard gives the selection, and writing
#                          back what it said first puts the image back (the words aren't written)
#   a newer copy           copied after Zen's ⌘C by someone else: left alone
#   text written back      text on the clipboard, ⌘C, the text written back: written as it is
#
# Brings the test app in front, so it waits until the Mac has been idle for 30 s and stops if someone uses it. Puts back
# the app that was in front and what the clipboard held, every format of it (and won't start over a password a
# password manager copied: put back, it wouldn't be cleared in time). Takes about 15 seconds.
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch), with Accessibility granted.
# Usage: Scripts/clipboard-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build."
  exit 1
}
IMAGE="$PWD/site/public/assets/email/icon-heart.png"
WORK="${TMPDIR:-/tmp}/zen-context-test"  # the test app, shared with context-test.sh
mkdir -p "$WORK"
KEPT="$(mktemp -d -t zen-clipboard)"  # what the clipboard held: only the user can read it, and it's gone at the end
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
board() { osascript -l JavaScript Scripts/clipboard.js "$1" "$KEPT" "${@:2}"; }  # see Scripts/clipboard.js
tell() { local id=$1; shift; post "com.pixelzen.dictation-test.$id" do "$@"; sleep 0.15; }
dump() {  # bundle id → its "field=text" lines (it's running and answering)
  local out="$WORK/dump-$1.txt"
  rm -f "$out"
  tell $1 dump out "$out"
  for _ in {1..30}; do [[ -s "$out" ]] && break; sleep 0.1; done
  [[ -s "$out" ]] && cat "$out"
}
front_id() { lsappinfo info -only bundleid "$(lsappinfo front)" | sed -n 's/.*"CFBundleIdentifier"="\(.*\)".*/\1/p'; }
control() {  # a ControlAction as JSON → what the brain would get back (its first line "OK in 0.1 s" left off)
  local out="$WORK/control.txt"
  rm -f "$out"
  post com.pixelzen.app.action action control json "$1" out "$out"
  for _ in {1..100}; do [[ -s "$out" ]] && break; sleep 0.1; done
  [[ -s "$out" ]] && tail -n +2 "$out" || print -r -- "(no result)"
}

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
# Seconds since the last key, click or pointer move. Zen's own ⌘C counts as a key press too, so only one after it
# (ZEN_KEYS_AT, set after each of Zen's) means someone.
typeset -F SECONDS
ZEN_KEYS_AT=0
pressed_seconds() {
  osascript -l JavaScript -e 'ObjC.import("CoreGraphics")
    Math.min(...[10, 1, 3, 25, 5, 22].map((type) => $.CGEventSourceSecondsSinceLastEventType(1, type)))'
}
stop_if_someone_is_here() {
  local since=$(( SECONDS - (ZEN_KEYS_AT > STARTED ? ZEN_KEYS_AT : STARTED) ))
  (( $(pressed_seconds) < since - 0.5 )) || return 0
  echo "Someone is using the Mac: stopped"
  exit 1
}

FAILED=0
ok() { print -r -- "  ✔ $1"; }
fail() { print -r -- "  ✘ $1"; FAILED=1; }
check() {  # what it is, what came, what should have
  [[ "$2" == "$3" ]] && ok "$1" || fail "$1: \"$2\", not \"$3\""
}

[[ "$(board secret)" == "no" ]] || { echo "The clipboard holds a password: try again once it's cleared"; exit 1; }
for _ in {1..5}; do
  [[ -n "$(dump $APP_ID)" ]] && break
  open -g "$WORK/$APP.app" 2>/dev/null || true
  for _ in {1..10}; do [[ -n "$(dump $APP_ID)" ]] && break; sleep 0.2; done
done
[[ -n "$(dump $APP_ID)" ]] || { echo "✘ $APP didn't start"; exit 1; }
wait_idle 30 || { echo "The Mac is in use: try again when it's free"; exit 1; }
STARTED=$SECONDS
FRONT=$(front_id)
board keep >/dev/null || { echo "Couldn't keep what the clipboard holds: nothing done"; exit 1; }
restore() {
  # What the test put there goes; anything someone copied meanwhile stays.
  [[ "$(board touched "${TEXT:-}|copied by someone else|Buy milk" "$IMAGE")" == "by the test" ]] && board putBack >/dev/null
  rm -rf "$KEPT"
  tell $APP_ID quit
  [[ -n "$FRONT" ]] && open -b "$FRONT" 2>/dev/null
}
trap restore EXIT

# The test app in front, "the tram 28 starts at Martim Moniz" selected.
TEXT="Flights land at 9:40 on Friday. The hotel is near Rossio, and the tram 28 starts at Martim Moniz."
SELECTION="the tram 28 starts at Martim Moniz"
tell $APP_ID reset
tell $APP_ID title window A title "Trip notes – Lisbon"
tell $APP_ID fill field A text "$TEXT"
open "$WORK/$APP.app"
for _ in {1..20}; do [[ "$(front_id)" == "$APP_ID" ]] && break; sleep 0.1; done
tell $APP_ID front field A
tell $APP_ID select field A from 62 length 34
sleep 0.3

echo "→ A copy to read"
board image "$IMAGE" >/dev/null
control '{"name":"ui_elements"}' >/dev/null  # a look first, as a model takes one
check "read_clipboard: no text" "$(control '{"name":"read_clipboard"}')" "The clipboard has no text."
check "⌘C" "$(control '{"name":"key","text":"cmd+c"}')" "Pressed cmd+c."
ZEN_KEYS_AT=$SECONDS
check "read_clipboard: the selection" "$(control '{"name":"read_clipboard"}')" "$SELECTION"
check "its words written back" "$(control '{"name":"write_clipboard","text":"The clipboard has no text."}')" \
  "Put back what the clipboard held before."
check "  the clipboard holds" "$(board holds "$IMAGE")" "the image"
stop_if_someone_is_here

echo "→ A newer copy"
check "⌘C" "$(control '{"name":"key","text":"cmd+c"}')" "Pressed cmd+c."
ZEN_KEYS_AT=$SECONDS
board text "copied by someone else" >/dev/null
check "its words written back" "$(control '{"name":"write_clipboard","text":"The clipboard has no text."}')" \
  "Something new was copied since, so the clipboard is left as it is."
check "  the clipboard holds" "$(board holds "$IMAGE")" 'no image and "copied by someone else"'
stop_if_someone_is_here

echo "→ Text written back"
board text "Buy milk" >/dev/null
check "⌘C" "$(control '{"name":"key","text":"cmd+c"}')" "Pressed cmd+c."
ZEN_KEYS_AT=$SECONDS
check "read_clipboard: the selection" "$(control '{"name":"read_clipboard"}')" "$SELECTION"
check "the text written back" "$(control '{"name":"write_clipboard","text":"Buy milk"}')" \
  "Copied 8 characters to the clipboard."
check "  the clipboard holds" "$(board holds "$IMAGE")" 'no image and "Buy milk"'

(( FAILED )) && { echo "clipboard: FAILED"; exit 1; }
echo "clipboard: all passed"
