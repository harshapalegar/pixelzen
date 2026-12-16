#!/bin/zsh
# What's new after an update (FOUNDATION-PLAN §11, TESTING.md §10), in the running PixelZen. Silent: the card makes no
# sound. Each row checks the log, config.json and what the island shows:
#
#   this launch          the running version was noted or shown once (`lastSeenVersion` in config.json)
#   the card             the dev hook `whatsNew` shows the card for the newest version in the changelog the app
#                        carries, "New in <version>" with See what's new and OK; OK puts it away, and the version
#                        noted stays the running one
#   no entry             a version the changelog doesn't have shows nothing
#
# See what's new isn't pressed: it opens the site in your browser.
# Waits until the Mac has been idle for 30 s and stops if someone uses it. Takes about 10 seconds.
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch).
# Usage: Scripts/whats-new-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
CONFIG="$HOME/.pixelzen/config.json"
PID=$(pgrep -x PixelZen | head -1)
[[ -n "$PID" ]] || { echo "PixelZen isn't running"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build."
  exit 1
}
APP="$(ps -o comm= -p "$PID")"
APP="${APP%/Contents/MacOS/PixelZen}"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
CHANGELOG="$APP/Contents/Resources/changelog.json"
[[ -f "$CHANGELOG" ]] || { echo "$APP has no changelog.json: build it again with ./build.sh"; exit 1; }
WORK="$(mktemp -d -t zen-whats-new)"
POST="$WORK/post.js"
cat > "$POST" <<'JS'
function run(argv) {
  ObjC.import("Foundation")
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    argv[0], $(), $(JSON.parse(argv[1])), true)
}
JS
post() { osascript -l JavaScript "$POST" "$1" "$2" >/dev/null; }  # name, userInfo as JSON
zen() { post com.pixelzen.app.action "{\"action\": \"$1\"${2:+, $2}}"; }  # action, more of the userInfo

mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
since() { tail -n +"$((START + 1))" "$LOG"; }
logged() { [[ -n "$(since | grep -F -- "$1")" ]]; }
await() {  # fixed text [seconds]: a log line since the mark
  local tries=$(( ${2:-5} * 10 ))
  for _ in $(seq $tries); do logged "$1" && return 0; sleep 0.1; done
  return 1
}
line() { since | grep -F -- "$1" | tail -1 | sed 's/^\[[^]]*\] //'; }
state() {  # what the dev hook `state` logs now: "state=idle task=idle … bar=moment "New in 1.0.18""
  mark
  zen state
  await "dev state: " 3 && line "dev state: " | sed 's/^dev state: //'
}
last_seen() { python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1])).get("lastSeenVersion") or "")' "$CONFIG"; }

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
stop_if_someone_is_here() {
  (( $(idle_seconds) < SECONDS - STARTED )) || return 0
  echo "Someone is using the Mac: stopped"
  exit 1
}

FAILED=0
ok() { print -r -- "  ✔ $1"; }
fail() { print -r -- "  ✘ $1"; FAILED=1; }

NOW=$(state)
[[ "$NOW" == "state=idle task=idle"*"tasks=0"*"paused=false"*"bar=hidden"* ]] || {
  echo "Zen is busy, paused or showing something ($NOW): try again when it's free"
  rm -rf "$WORK"
  exit 1
}
restore() {
  zen escape
  rm -rf "$WORK"
}
trap restore EXIT

wait_idle 30 || { echo "The Mac is in use: try again when it's free"; exit 1; }
STARTED=$SECONDS

echo "→ This launch ($VERSION)"
SEEN=$(last_seen)
NOTED=$(grep -E "whats new: (noted|shown for) " "$LOG" | tail -1 | sed 's/^\[[^]]*\] //')
if [[ "$SEEN" == "$VERSION" ]]; then
  ok "noted as seen: $VERSION (${NOTED:-no line in the log yet})"
else
  fail "lastSeenVersion is \"$SEEN\", not $VERSION (the check runs 8 s after launch; ${NOTED:-no line in the log yet})"
fi

NEWEST=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))[0]["version"])' "$CHANGELOG")
TITLE=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))[0]["title"])' "$CHANGELOG")
echo "→ The card for $NEWEST"
stop_if_someone_is_here
mark
zen whatsNew "\"version\": \"$NEWEST\""
if await "whats new: shown for $NEWEST" 3; then
  sleep 0.3
  NOW=$(state)
  if [[ "$NOW" == *"bar=moment \"New in $NEWEST\""* ]]; then
    ok "\"New in $NEWEST\": $TITLE"
  else
    fail "the island: $NOW"
  fi
  mark
  zen pressCard '"button": "secondary"'
  if await "dev pressCard: OK" 3; then
    sleep 0.6
    NOW=$(state)
    [[ "$NOW" == *"bar=hidden"* ]] && ok "OK puts it away" || fail "after OK: $NOW"
  else
    fail "no OK button ($(line 'dev pressCard'))"
  fi
else
  fail "not shown ($(since | grep -vE 'dev state' | tail -1 | sed 's/^\[[^]]*\] //'))"
fi
SEEN=$(last_seen)
[[ "$SEEN" == "$VERSION" ]] && ok "still noted as $VERSION" || fail "lastSeenVersion became \"$SEEN\""

echo "→ No entry"
stop_if_someone_is_here
mark
zen whatsNew '"version": "0.0.1"'
if await "dev whatsNew: no entry for 0.0.1" 3; then
  sleep 0.3
  NOW=$(state)
  [[ "$NOW" == *"bar=hidden"* ]] && ok "a version the changelog doesn't have: nothing shown" || fail "the island: $NOW"
else
  fail "0.0.1: $(since | grep -vE 'dev state' | tail -1 | sed 's/^\[[^]]*\] //')"
fi

echo
(( FAILED )) && echo "✘ Some rows failed" || echo "✔ All rows passed"
exit $FAILED
