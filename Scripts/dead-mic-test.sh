#!/bin/zsh
# Checks the dead-mic switch (docs/zen/FOUNDATION-PLAN.md §9) in the running PixelZen. A virtual input that sends only
# silence (Microsoft Teams Audio, BlackHole, Loopback: the first one installed, or --mic <uid>) stands in for a dead
# mic, picked in Settings:
#   1. a talk: within about 3 s Zen finds it silent, moves to the next real mic without ending the listen, and the bar
#      says so ("Listening with …");
#   2. the next talk (the half hour isn't up): straight to the real mic, the silent one left out as if unplugged;
#   3. "Hey Zen": it stays on the mic you picked (it may be muted on purpose) and pauses, "your chosen mic sends no
#      sound", trying again in a minute; it never opens another mic;
#   4. picking a mic in Settings forgets what was found: the next talk tries the silent one again, and moves off it.
# Each listen is cancelled (Esc) once it's checked, so nothing said meanwhile is sent. Your mic and "Hey Zen" settings
# are put back at the end, even when the script is stopped (Ctrl-C).
# Needs a local build (./build.sh) running with dev hooks on. It first waits until Zen has been left alone for two
# minutes, so it never cuts off something you asked (--now: don't wait).
# Usage: Scripts/dead-mic-test.sh [--mic <uid>] [--now]
set -uo pipefail
cd "$(dirname "$0")/.."
MIC=""; NOW=0
while (( $# )); do
  case $1 in
    --mic) MIC=${2:-}; shift ;;
    --now) NOW=1 ;;
    *) print -r -- "usage: Scripts/dead-mic-test.sh [--mic <uid>] [--now]"; exit 2 ;;
  esac
  shift
done
LOG="$HOME/.pixelzen/zen.log"
CONFIG="$HOME/.pixelzen/config.json"
WORK="${TMPDIR:-/tmp}/zen-dead-mic-test"
mkdir -p "$WORK"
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

mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
since() { tail -n +"$((START + 1))" "$LOG"; }
logged() { [[ -n "$(since | grep -F -- "$1")" ]]; }
await() {  # fixed text [seconds]: a log line since the mark
  local tries=$(( ${2:-5} * 10 ))
  for _ in $(seq $tries); do logged "$1" && return 0; sleep 0.1; done
  return 1
}
line() { since | grep -F -- "$1" | tail -1 | sed 's/^\[[^]]*\] //'; }
stamp() { since | grep -F -- "$1" | head -1 | sed -E 's/^\[([^]]*)\].*/\1/'; }
gap() {  # seconds between two log stamps
  python3 -I -c 'import sys, datetime as d
f = lambda s: d.datetime.strptime(s, "%Y-%m-%d %H:%M:%S.%f")
print(f"{(f(sys.argv[2]) - f(sys.argv[1])).total_seconds():.1f}")' "$1" "$2"
}

FAILED=0
ok() { print -r -- "  ✔ $1"; }
fail() { print -r -- "  ✘ $1"; FAILED=1; }

state() {  # the app's own account of what it's doing now
  local saved=$START
  mark; zen state
  await "dev state:" 3 && line "dev state:" | sed 's/^dev state: //'
  START=$saved
}
last_use() {  # seconds since a line that means someone used Zen (a talk, a reply, "Hey Zen", a task)
  python3 -I - "$LOG" <<'PY'
import re, sys, time, datetime
use = re.compile(r"^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\.\d+\] (state: |heard \[|wake: heard|task: )")
last = None
with open(sys.argv[1], errors="replace") as f:
    for line in f.readlines()[-4000:]:
        m = use.match(line)
        if m: last = m.group(1)
print(99999 if last is None else int(time.time() - datetime.datetime.strptime(last, "%Y-%m-%d %H:%M:%S").timestamp()))
PY
}
wait_unused() {
  local said=0
  while :; do
    local ago=$(last_use) now=$(state)
    (( ago >= 120 )) && [[ $now == "state=idle task=idle"*"tasks=0"* ]] && return 0
    (( said )) || print -r -- "  … waiting until Zen has been left alone for two minutes (--now: don't wait)"
    said=1
    sleep 15
  done
}

print -r -- "0. The mics"
mark; zen mics
if ! await "dev mics:" 3; then
  print -r -- "  No answer from Zen: is a local build (./build.sh) running, with dev hooks on?"
  exit 1
fi
MICS=$(line "dev mics:" | sed 's/^dev mics: //')
SILENT=""; SILENT_NAME=""; REAL=0
for entry in "${(@s: ; :)MICS}"; do
  uid=${entry%%|*}; rest=${entry#*|}; name=${rest%|*}; kind=${rest##*|}
  [[ $uid == CADefaultDeviceAggregate* ]] && continue  # macOS's own stand-in for the default input: a real mic
  [[ $kind != virtual ]] && REAL=1
  if [[ -z $SILENT && ( $uid == "$MIC" || ( -z $MIC && $kind == virtual ) ) ]]; then
    SILENT=$uid; SILENT_NAME=$name
  fi
done
if [[ -z $SILENT ]]; then
  print -r -- "  No ${MIC:-virtual input} to stand in for a dead mic: install BlackHole or Loopback, or pass"
  print -r -- "  --mic <uid>."
  print -r -- "  The mics: $MICS"
  exit 2
fi
(( REAL )) || { print -r -- "  No real mic to move to: plug one in, or open the lid."; exit 2; }
ok "${SILENT_NAME} (${SILENT}) stands in for a dead mic"
(( NOW )) || wait_unused

settings() {  # the mic and "Hey Zen" settings, as setConfig takes them
  python3 -I -c 'import json, sys
c = json.load(open(sys.argv[1]))
wake = {"isEnabled": (c.get("wake") or {}).get("isEnabled", False)}
print(json.dumps({"microphone": c.get("microphone"), "wake": wake}))' "$CONFIG"
}
ORIGINAL=$(settings)
print -r -- "  your settings, put back at the end: $ORIGINAL"
restore() { zen setConfig json "$ORIGINAL"; }
trap 'print -r -- "  stopped: putting your settings back"; zen escape; restore; exit 130' INT TERM

cancel() {  # Esc: the listen ends, nothing sent
  mark; zen escape
  await "-> idle" 3 || fail "Esc didn't end the listen"
  sleep 1
}
moved_to() { line "sent only silence; listening with " | sed -E 's/.* listening with (.*) instead$/\1/'; }

print -r -- "1. A talk on ${SILENT_NAME}"
zen setConfig json "{\"microphone\": \"$SILENT\", \"wake\": {\"isEnabled\": false}}"
sleep 1.5
mark; zen talk
await "state: idle -> listening" 3 || fail "it didn't start listening"
NEXT=""
if await "audio: ${SILENT_NAME} sent only silence; listening with " 8; then
  NEXT=$(moved_to)
  IN=$(gap "$(stamp "state: idle -> listening")" "$(stamp "sent only silence; listening with")")
  ok "found it silent and moved to ${NEXT}, ${IN} s in"
else
  fail "it never moved off ${SILENT_NAME}"
fi
if [[ -n $NEXT ]]; then
  if await "audio: switching from ${SILENT_NAME} to ${NEXT}" 3 || await "from ${NEXT}" 1; then
    ok "capture opened ${NEXT}"
  else
    fail "capture didn't open ${NEXT}"
  fi
  NOW_STATE=$(state)
  [[ $NOW_STATE == *"\"Listening with ${NEXT}\""* ]] && ok "the bar says \"Listening with ${NEXT}\"" ||
    fail "the bar: $NOW_STATE"
  sleep 3  # the real mic hears the room: the listen goes on, with no card
  NOW_STATE=$(state)
  [[ $NOW_STATE == "state=listening"* ]] && ok "still listening 3 s later" || fail "the listen ended: $NOW_STATE"
  [[ -z "$(since | grep -F "sent only silence" | grep -vF "listening with")" ]] && ok "no card" ||
    fail "a card: $(since | grep -F "sent only silence" | tail -1)"
fi
cancel

print -r -- "2. The next talk, within the half hour"
mark; zen talk
await "state: idle -> listening" 3 || fail "it didn't start listening"
sleep 4
logged "sent only silence" && fail "it tried ${SILENT_NAME} again: $(line "sent only silence")" ||
  ok "no silence found in 4 s"
logged "from ${SILENT_NAME}" && fail "it opened ${SILENT_NAME}" || ok "${SILENT_NAME} left out, as if unplugged"
cancel

print -r -- "3. \"Hey Zen\" with ${SILENT_NAME} picked"
mark; zen setConfig json '{"wake": {"isEnabled": true}}'
if await "wake: ${SILENT_NAME} sends only silence; trying again in a minute" 15 ||
  await "wake: the mic stopped (noAudio" 1; then
  ok "found it silent: $(line "trying again in a minute")"
else
  fail "it never found ${SILENT_NAME} silent$(logged "wake: paused" && print -r -- ": $(line "wake: paused")")"
fi
await "wake: paused: your chosen mic sends no sound" 3 && ok "paused: your chosen mic sends no sound" ||
  fail "the pause: $(line "wake: ")"
OTHER=$(since | grep -E "audio: capturing|wake: switching to|listening with" | grep -vF -- "${SILENT_NAME}" | tail -1)
[[ -z $OTHER ]] && ok "it stayed on the mic you picked" || fail "it opened another mic: $OTHER"

print -r -- "4. Picking a mic again forgets what was found"
zen setConfig json '{"wake": {"isEnabled": false}, "microphone": null}'
sleep 1
zen setConfig json "{\"microphone\": \"$SILENT\"}"
sleep 1.5
mark; zen talk
await "state: idle -> listening" 3 || fail "it didn't start listening"
await "audio: ${SILENT_NAME} sent only silence; listening with " 8 &&
  ok "tried ${SILENT_NAME} again and moved to $(moved_to)" || fail "it didn't try ${SILENT_NAME} again"
cancel

restore
trap - INT TERM
sleep 1
AFTER=$(settings)
[[ $AFTER == "$ORIGINAL" ]] && ok "your settings are back" || fail "settings now $AFTER, were $ORIGINAL"
(( FAILED )) && { print -r -- "FAILED"; exit 1; }
print -r -- "All passed"
