#!/bin/zsh
# Quiet on real calls and while the screen is mirrored (FOUNDATION-PLAN §11, TESTING.md §10), in the running PixelZen:
# what Zen would say on its own is shown instead, with no chime. The dev hook `fakeCall` makes Zen take the Mac to be
# on a call (or mirrored) without one, and each row checks the log and what the island shows:
#
#   a reply that waited   on a call: shown with "You're on a call", Say it and Copy, not said (the dev hook
#                         `engineResult`: a reply down the real path, no AI used)
#   a task done           its card, no chime, not said (a pretend task from the dev hook `task`)
#   mirrored              a reply that waited: shown with "Your screen is mirrored"
#   no call               the check says so, and the real check finds none here (nothing else has the mic)
#   --aloud               also the rows that make a sound: Say it says the reply; with no call, a reply that waited is
#                         said; what you ask on a call ("what time is it") is answered out loud, as always
#
# Waits until the Mac has been idle for 30 s and stops if someone uses it. Puts back the real check, silent mode and
# the island afterwards, even when stopped. Takes about 20 seconds.
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch).
# Usage: Scripts/calls-test.sh [--aloud]
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
CONFIG="$HOME/.pixelzen/config.json"
ALOUD=0
case "${1:-}" in
  --aloud) ALOUD=1 ;;
  "") ;;
  *) echo "Usage: Scripts/calls-test.sh [--aloud]"; exit 1 ;;
esac
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build."
  exit 1
}
WORK="$(mktemp -d -t zen-calls)"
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
mark
since() { tail -n +"$((START + 1))" "$LOG"; }
logged() { [[ -n "$(since | grep -F -- "$1")" ]]; }
await() {  # fixed text [seconds]: a log line since the mark
  local tries=$(( ${2:-5} * 10 ))
  for _ in $(seq $tries); do logged "$1" && return 0; sleep 0.1; done
  return 1
}
line() { since | grep -F -- "$1" | tail -1 | sed 's/^\[[^]]*\] //'; }
state() {  # what the dev hook `state` logs now: "state=idle task=idle … bar=replied "Zen""
  local before=$START
  mark
  zen state
  await "dev state: " 3 && line "dev state: " | sed 's/^dev state: //'
  START=$before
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

quiet_reply() {  # what the reply's row is called, the reason logged, the note: shown, not said
  local wanted="reply shown, not said: $2 [Say it, Copy]"
  if ! await "$wanted" 4; then
    fail "$1: not kept quiet ($(since | grep -vE 'dev state' | tail -1 | sed 's/^\[[^]]*\] //'))"
    return
  fi
  sleep 0.3
  local now=$(state)
  if [[ "$now" == *"speech=false"* && "$now" == *'bar=replied "Zen"'* ]]; then
    ok "$1: on screen with Say it and Copy, not said"
  else
    fail "$1: $now"
  fi
}

NOW=$(state)
[[ "$NOW" == "state=idle task=idle"*"tasks=0"*"paused=false"*"bar=hidden"* ]] || {
  echo "Zen is busy, paused or showing something ($NOW): try again when it's free"
  rm -rf "$WORK"
  exit 1
}
SILENT=$(python3 -I -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1])).get("isSilentMode", False)))' "$CONFIG")
restore() {
  zen fakeCall '"app": "real"'
  zen task '"job": "tquiet", "status": "gone"'
  set_config "{\"isSilentMode\": $SILENT}"
  zen escape
  rm -rf "$WORK"
}
trap restore EXIT

wait_idle 30 || { echo "The Mac is in use: try again when it's free"; exit 1; }
STARTED=$SECONDS
set_config '{"isSilentMode": false}'
sleep 0.5

echo "→ On a call"
mark
zen fakeCall '"app": "zoom.us"'
await "dev fakeCall: zoom.us → on a call in zoom.us" 3 && ok "Zen takes the Mac to be on a call in zoom.us" \
  || fail "fakeCall: $(line 'dev fakeCall')"

stop_if_someone_is_here
mark
zen engineResult "\"text\": \"This reply waited while you were on a call.\", \"error\": \"0\""
quiet_reply "a reply that waited" "on a call in zoom.us"
if (( ALOUD )); then
  mark
  zen pressCard '"button": "primary"'
  if await "quiet: said anyway, as asked" 3; then
    sleep 0.5
    NOW=$(state)
    [[ "$NOW" == "state=speaking"* ]] && ok "  Say it: said out loud" || fail "  Say it: $NOW"
    sleep 3
  else
    fail "  Say it: $(since | tail -1 | sed 's/^\[[^]]*\] //')"
  fi
fi
zen escape
sleep 0.5

stop_if_someone_is_here
mark
zen task '"job": "tquiet", "name": "Quiet test", "status": "running"'
await "dev task: tquiet [Quiet test] running" 3
sleep 0.3
mark
zen engineResult "\"text\": \"The quiet test task is done.\", \"error\": \"0\", \"job\": \"tquiet\""
if await "task done: shown, not said (on a call in zoom.us) [Quiet test]" 4; then
  sleep 0.3
  NOW=$(state)
  if [[ "$NOW" == *"speech=false"* && "$NOW" == *'bar=moment "Task done"'* ]]; then
    ok "a task done: its card, not said"
  else
    fail "a task done: $NOW"
  fi
else
  fail "a task done: $(since | grep -vE 'dev state' | tail -1 | sed 's/^\[[^]]*\] //')"
fi
zen task '"job": "tquiet", "status": "gone"'
zen escape
sleep 0.5

if (( ALOUD )); then
  stop_if_someone_is_here
  mark
  hear "What time is it?"
  if await "quick: time -> " 4; then
    sleep 0.4
    NOW=$(state)
    [[ "$NOW" == "state=speaking"* ]] && ok "\"what time is it\" on a call: answered out loud, as always" \
      || fail "\"what time is it\" on a call: $NOW"
    sleep 3
  else
    fail "\"what time is it\": $(since | tail -1 | sed 's/^\[[^]]*\] //')"
  fi
  zen escape
  sleep 0.5
fi

echo "→ Mirrored"
stop_if_someone_is_here
zen fakeCall '"app": "mirrored"'
sleep 0.3
mark
zen engineResult "\"text\": \"This reply waited while your screen was mirrored.\", \"error\": \"0\""
quiet_reply "a reply that waited" "the screen is mirrored"
zen escape
sleep 0.5

echo "→ No call"
mark
zen fakeCall '"app": "real"'
if await "dev fakeCall: real → " 3; then
  REAL=$(line "dev fakeCall: real → " | sed 's/^dev fakeCall: real → //')
  [[ "$REAL" == "free to speak" ]] && ok "the real check: free to speak (no other app has the mic, no mirrored display)" \
    || print -r -- "  · the real check: $REAL (another app has the mic or a display is mirrored)"
fi
zen fakeCall '"app": "none"'
if (( ALOUD )); then
  stop_if_someone_is_here
  mark
  zen engineResult "\"text\": \"No call now, so you hear this.\", \"error\": \"0\""
  sleep 1
  NOW=$(state)
  if ! logged "reply shown, not said" && [[ "$NOW" == "state=speaking"* ]]; then
    ok "a reply that waited: said"
  else
    fail "a reply that waited, no call: $(line 'reply') · $NOW"
  fi
  sleep 3
  zen escape
fi

(( FAILED )) && { echo "calls: FAILED"; exit 1; }
echo "calls: all passed"
