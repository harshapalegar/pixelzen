#!/bin/zsh
# Settings by voice (FOUNDATION-PLAN §11, TESTING.md §10), in the running PixelZen. Each line goes in through the dev
# hook `com.pixelzen.app.say` as if you'd said it, and each row checks the log's "setting: …" line, config.json and
# what the island shows. Silent mode stays on, so Zen shows its replies and says nothing aloud:
#
#   pace       "talk faster" up to 1.5× and past it, "speak a little slower", "talk normally"
#   Hey Zen    "turn on Hey Zen", "turn hey zen off" (the mic is on for Hey Zen for a second in between)
#   silent     "go silent"; "stay quiet for 10 minutes", then silent mode switched off by hand: the time goes too
#   a minute   "be quiet for 1 minute" and "pause for 1 minute": the talk key refused while paused, then both over on
#              time (most of the run is this minute)
#   --aloud    also "you can talk again", which Zen answers out loud ("Okay, I'll talk again.")
#
# Waits until the Mac has been idle for 30 s and stops if someone uses it (the island shows each reply). Puts back your
# speed, Hey Zen and silent mode afterwards, even when stopped, and ends its pause. Takes about 2 minutes.
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch).
# Usage: Scripts/settings-voice-test.sh [--aloud]
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
CONFIG="$HOME/.pixelzen/config.json"
ALOUD=0
case "${1:-}" in
  --aloud) ALOUD=1 ;;
  "") ;;
  *) echo "Usage: Scripts/settings-voice-test.sh [--aloud]"; exit 1 ;;
esac
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build."
  exit 1
}
WORK="$(mktemp -d -t zen-settings-voice)"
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
zen() { post com.pixelzen.app.action "{\"action\": \"$1\"}"; }
set_config() { post com.pixelzen.app.action "{\"action\": \"setConfig\", \"json\": $(quoted "$1")}"; }

mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
since() { tail -n +"$((START + 1))" "$LOG"; }
logged() { [[ -n "$(since | grep -F -- "$1")" ]]; }
await() {  # fixed text [seconds]: a log line since the mark
  local tries=$(( ${2:-5} * 10 ))
  for _ in $(seq $tries); do logged "$1" && return 0; sleep 0.1; done
  return 1
}
line() { since | grep -F -- "$1" | tail -1 | sed 's/^\[[^]]*\] //'; }
state() {  # what the dev hook `state` logs now: "state=idle task=idle … paused=false bar=notice "…""
  mark
  zen state
  await "dev state: " 3 && line "dev state: " | sed 's/^dev state: //'
}

# config.json, read with Python: `c` is the config; silentModeUntil is in seconds since 2001 (Swift's Date).
cfg() {
  python3 -I -c 'import json, sys, time
c = json.load(open(sys.argv[1]))
left = None if c.get("silentModeUntil") is None else c["silentModeUntil"] + 978307200 - time.time()
print(eval(sys.argv[2]))' "$CONFIG" "$1"
}
is() { [[ "$(cfg "$1")" == True ]]; }
peek() {
  cfg '"speed %s, Hey Zen %s, silent %s, until %s" % (c["textToSpeech"].get("speed"), c["wake"]["isEnabled"],
    c["isSilentMode"], None if left is None else "%+.0f s" % left)'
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
someone_is_here() { (( $(idle_seconds) < SECONDS - STARTED )); }
stop_if_someone_is_here() {
  someone_is_here || return 0
  echo "Someone is using the Mac: stopped"
  exit 1
}

FAILED=0
ok() { print -r -- "  ✔ $1"; }
fail() { print -r -- "  ✘ $1"; FAILED=1; }

# said "what's said" "the log line after 'setting: ' (a pattern)" "a check over the config (Python)" ["the island"]
said() {
  stop_if_someone_is_here
  local what=$1 want=$2 check=$3 shown=${4-}
  local problems=()
  mark
  hear "$what"
  if ! await "setting: " 4; then
    fail "\"$what\": not taken as a setting ($(since | grep -vE 'dev state|kokoro: ready' | tail -1 | sed 's/^\[[^]]*\] //'))"
    return
  fi
  local got=$(line "setting: ")
  sleep 0.3  # config.json is written right after the line
  [[ "$got" == "setting: "${~want} ]] || problems+=("logged ${(qq)got}")
  is "$check" || problems+=("config: $(peek)")
  if [[ -n "$shown" ]]; then
    local now=$(state)
    [[ "$now" == *"bar=notice \"$shown"* ]] || problems+=("the island: ${now#*bar=}")
  fi
  if (( ${#problems} )); then
    fail "\"$what\": ${(j:; :)problems}"
  else
    ok "\"$what\" → ${got#setting: }"
  fi
}

NOW=$(state)
[[ "$NOW" == "state=idle task=idle"*"tasks=0"*"paused=false"* ]] || {
  echo "Zen is busy or paused ($NOW): try again when it's free"
  exit 1
}
cp "$CONFIG" "$WORK/before.json"
RESTORE=$(python3 -I -c 'import json, sys
c = json.load(open(sys.argv[1]))
wake = c.get("wake", {})
print(json.dumps({"textToSpeech": {"speed": c.get("textToSpeech", {}).get("speed", 1)},
  "wake": {"isEnabled": wake.get("isEnabled", False), "hasOffered": wake.get("hasOffered", False)},
  "isSilentMode": c.get("isSilentMode", False), "silentModeUntil": c.get("silentModeUntil")}))' "$WORK/before.json")
restore() {
  set_config "$RESTORE"
  [[ "$(state)" == *"paused=true"* ]] && zen resume
  sleep 0.5
  print -r -- "→ Put back: $(peek)"
  rm -rf "$WORK"
}
trap restore EXIT

wait_idle 30 || { echo "The Mac is in use: try again when it's free"; exit 1; }
STARTED=$SECONDS
set_config '{"textToSpeech": {"speed": 1}, "wake": {"isEnabled": false}, "isSilentMode": true, "silentModeUntil": null}'
sleep 1
is 'c["textToSpeech"]["speed"] == 1 and c["isSilentMode"]' || { fail "couldn't set the speed and silent mode: $(peek)"; exit 1; }

echo "→ Pace"
said "Talk faster" 'pace faster -> "Okay, faster."' 'c["textToSpeech"]["speed"] == 1.15' "Okay, faster."
said "Can you talk a bit faster, please?" 'pace faster -> "Okay, faster."' 'c["textToSpeech"]["speed"] == 1.3' \
  "Okay, faster."
said "Speak a little slower." 'pace slower -> "Okay, slower."' 'c["textToSpeech"]["speed"] == 1.15' "Okay, slower."
said "You're talking too slow" 'pace faster -> "Okay, faster."' 'c["textToSpeech"]["speed"] == 1.3'
said "Speed up" 'pace faster -> "Okay, faster."' 'c["textToSpeech"]["speed"] == 1.5'
said "faster" 'pace faster -> "This is as fast as I go."' 'c["textToSpeech"]["speed"] == 1.5' \
  "This is as fast as I go."
said "Talk normally" 'pace usual -> "Back to my usual pace."' 'c["textToSpeech"]["speed"] == 1' \
  "Back to my usual pace."

echo "→ Hey Zen"
said "Turn on Hey Zen" "wake on -> \"Hey Zen's on.\"" 'c["wake"]["isEnabled"]' "Hey Zen's on."
said "turn hey zen off" "wake off -> \"Hey Zen's off.\"" 'not c["wake"]["isEnabled"]' "Hey Zen's off."

echo "→ Silent mode"
said "Go silent" "quiet until turned off -> \"Silent mode's already on.\"" \
  'c["isSilentMode"] and left is None' "Silent mode's already on."
said "Stay quiet for 10 minutes" 'quiet 10 min -> "Quiet until *."' 'c["isSilentMode"] and abs(left - 600) < 10' \
  "Quiet until "
stop_if_someone_is_here
set_config '{"isSilentMode": false}'  # as the switch in Settings does
sleep 1
if is 'not c["isSilentMode"] and left is None'; then
  ok "switched off by hand: the 10 minutes went too"
else
  fail "switched off by hand: $(peek)"
fi
set_config '{"isSilentMode": true}'
sleep 0.5

echo "→ For a minute"
said "Be quiet for 1 minute" 'quiet 1 min -> "Quiet until *."' 'c["isSilentMode"] and abs(left - 60) < 3' \
  "Quiet until "
QUIET_AT=$SECONDS
said "pause for 1 minute" 'pause 1 min' 'c["isSilentMode"]' "PAUSED · 1 MIN"
PAUSE_AT=$SECONDS
stop_if_someone_is_here
zen talk
sleep 0.4
NOW=$(state)
if [[ "$NOW" == *"listening=false"*"paused=true"*'bar=notice "PAUSED · '* ]]; then
  ok "the talk key while paused: refused (${NOW#*bar=notice })"
else
  fail "the talk key while paused: $NOW"
  zen stop
fi
print -r -- "  … waiting out the minute"
mark
if await "setting: quiet time is over" 75; then
  QUIET_TOOK=$(( SECONDS - QUIET_AT ))
  if is 'not c["isSilentMode"] and left is None' && (( QUIET_TOOK >= 57 && QUIET_TOOK <= 64 )); then
    ok "quiet for a minute: over after ${QUIET_TOOK} s, silent mode off"
  else
    fail "quiet for a minute: over after ${QUIET_TOOK} s; $(peek)"
  fi
else
  fail "quiet for a minute: not over after 75 s ($(peek))"
fi
if await "pause: over" 10; then
  PAUSE_TOOK=$(( SECONDS - PAUSE_AT ))
  NOW=$(state)
  if [[ "$NOW" == *"paused=false"* ]] && (( PAUSE_TOOK >= 57 && PAUSE_TOOK <= 64 )); then
    ok "paused for a minute: back after ${PAUSE_TOOK} s"
  else
    fail "paused for a minute: back after ${PAUSE_TOOK} s; $NOW"
  fi
else
  fail "paused for a minute: not back after 75 s"
fi

if (( ALOUD )); then
  echo "→ Out loud"
  set_config '{"isSilentMode": true}'
  sleep 0.5
  said "You can talk again" "talk again -> \"Okay, I'll talk again.\"" 'not c["isSilentMode"] and left is None'
  sleep 0.5
  NOW=$(state)
  [[ "$NOW" == "state=speaking"* ]] && ok "said out loud" || fail "not said out loud: $NOW"
  sleep 2
fi

(( FAILED )) && { echo "settings by voice: FAILED"; exit 1; }
echo "settings by voice: all passed"
