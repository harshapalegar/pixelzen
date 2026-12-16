#!/bin/zsh
# A muted Mac (FOUNDATION-PLAN §11, TESTING.md §10), in the running PixelZen: a reply that would be said to nobody stays
# on screen with Copy and Turn sound up. The dev hook `fakeMuted` makes the Mac's sound count as muted without touching
# yours, and each row checks the log and what the island shows:
#
#   a reply from the engine   shown, not said, with both buttons (the dev hook `engineResult`: a reply down the real
#                             path, no AI used)
#   "what time is it"         Zen's own answer, the same
#   not muted                 the check says so
#   --aloud                   also the rows that make a sound: silent mode shows a reply as before, without the muted
#                             note (with its chime), and Turn sound up says the reply out loud
#
# Waits until the Mac has been idle for 30 s and stops if someone uses it. Puts back the real sound check and silent
# mode afterwards, even when stopped. Takes about 20 seconds.
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch).
# Usage: Scripts/muted-test.sh [--aloud]
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
CONFIG="$HOME/.pixelzen/config.json"
ALOUD=0
case "${1:-}" in
  --aloud) ALOUD=1 ;;
  "") ;;
  *) echo "Usage: Scripts/muted-test.sh [--aloud]"; exit 1 ;;
esac
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build."
  exit 1
}
WORK="$(mktemp -d -t zen-muted)"
trap 'rm -rf "$WORK"' EXIT
POST="$WORK/post.js"
cat > "$POST" <<'JS'
function run(argv) {
  ObjC.import("Foundation")
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    argv[0], $(), $(JSON.parse(argv[1])), true)
}
JS
post() { osascript -l JavaScript "$POST" "$1" "$2" >/dev/null; }  # name, userInfo as JSON
quoted() { python3 -I -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$1"; }
hear() { post com.pixelzen.app.say "{\"text\": $(quoted "$1"), \"instant\": true}"; }  # as if said
zen() { post com.pixelzen.app.action "{\"action\": \"$1\"${2:+, $2}}"; }  # action, more of the userInfo
set_config() { zen setConfig "\"json\": $(quoted "$1")"; }

mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
since() { tail -n +"$((START + 1))" "$LOG"; }
logged() { [[ -n "$(since | grep -F -- "$1")" ]]; }
await() {  # fixed text [seconds]: a log line since the mark
  local tries=$(( ${2:-5} * 10 ))
  for _ in $(seq $tries); do logged "$1" && return 0; sleep 0.1; done
  return 1
}
line() { since | grep -F -- "$1" | tail -1 | sed 's/^\[[^]]*\] //'; }
state() {  # what the dev hook `state` logs now: "state=idle task=idle … bar=replied "Zen""
  mark
  zen state
  await "dev state: " 3 && line "dev state: " | sed 's/^dev state: //'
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
stop_if_someone_is_here() {
  (( $(idle_seconds) < SECONDS - STARTED )) || return 0
  echo "Someone is using the Mac: stopped"
  exit 1
}

FAILED=0
ok() { print -r -- "  ✔ $1"; }
fail() { print -r -- "  ✘ $1"; FAILED=1; }
MUTED_LINE="reply shown, not said: the Mac is muted [Copy, Turn sound up]"

shown_muted() {  # what the row is called: the muted card is up, nothing is said
  if ! await "$MUTED_LINE" 4; then
    fail "$1: not shown as muted ($(since | grep -vE 'dev state' | tail -1 | sed 's/^\[[^]]*\] //'))"
    return
  fi
  sleep 0.3
  local now=$(state)
  if [[ "$now" == *"speech=false"* && "$now" == *'bar=replied "Zen"'* ]]; then
    ok "$1: on screen with Copy and Turn sound up, not said"
  else
    fail "$1: $now"
  fi
}

NOW=$(state)
[[ "$NOW" == "state=idle task=idle"*"tasks=0"*"paused=false"* ]] || {
  echo "Zen is busy or paused ($NOW): try again when it's free"
  exit 1
}
SILENT=$(python3 -I -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1])).get("isSilentMode", False)))' "$CONFIG")
restore() {
  zen fakeMuted '"on": "real"'
  set_config "{\"isSilentMode\": $SILENT}"
  zen escape
  rm -rf "$WORK"
}
trap restore EXIT

wait_idle 30 || { echo "The Mac is in use: try again when it's free"; exit 1; }
STARTED=$SECONDS
set_config '{"isSilentMode": false}'
sleep 0.5

echo "→ Muted"
mark
zen fakeMuted '"on": "1"'
await "dev fakeMuted: 1 → muted true" 3 && ok "the Mac's sound counts as muted" || fail "fakeMuted: $(line 'dev fakeMuted')"

stop_if_someone_is_here
mark
zen engineResult "\"text\": \"This reply came while your Mac was muted.\", \"error\": \"0\""
shown_muted "a reply from the engine"
zen escape
sleep 0.5

stop_if_someone_is_here
mark
hear "What time is it?"
shown_muted "\"what time is it\""
if logged "quick: time -> "; then ok "  answered by Zen itself: $(line 'quick: time -> ' | sed 's/^quick: time -> //')"; fi
zen escape
sleep 0.5

echo "→ Not muted"
mark
zen fakeMuted '"on": "0"'
await "dev fakeMuted: 0 → muted false" 3 && ok "the Mac's sound counts as heard" || fail "fakeMuted: $(line 'dev fakeMuted')"

if (( ALOUD )); then
  echo "→ Silent mode and muted (a chime)"
  stop_if_someone_is_here
  zen fakeMuted '"on": "1"'
  set_config '{"isSilentMode": true}'
  sleep 0.5
  mark
  zen engineResult "\"text\": \"Silent mode shows this its own way.\", \"error\": \"0\""
  sleep 1
  NOW=$(state)
  if ! logged "$MUTED_LINE" && [[ "$NOW" == *'bar=replied "Zen"'* ]]; then
    ok "silent mode: shown as before, no muted note"
  else
    fail "silent mode: $(line 'reply shown') · $NOW"
  fi
  zen escape
  set_config '{"isSilentMode": false}'
  sleep 0.5

  echo "→ Turn sound up (out loud)"
  zen fakeMuted '"on": "1"'
  sleep 0.3
  mark
  zen engineResult "\"text\": \"Now you can hear me.\", \"error\": \"0\""
  if await "$MUTED_LINE" 4; then
    sleep 0.5
    mark
    zen pressCard '"button": "primary"'
    if await "sound: turned up; saying the reply" 3; then
      sleep 0.5
      NOW=$(state)
      [[ "$NOW" == "state=speaking"* ]] && ok "Turn sound up: said out loud" || fail "Turn sound up: $NOW"
      sleep 3
    else
      fail "Turn sound up: $(since | tail -1)"
    fi
  else
    fail "Turn sound up: no muted card"
  fi
fi

(( FAILED )) && { echo "muted Mac: FAILED"; exit 1; }
echo "muted Mac: all passed"
