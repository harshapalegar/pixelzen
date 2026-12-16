#!/bin/zsh
# Checks that other apps' sound goes down smoothly while Zen listens and speaks, stays down until the answer, and comes
# back right after (docs/zen/DUCKING.md), in the running PixelZen with "Other apps: Lower". Plays a music track
# underneath, runs spoken turns (a real listen on the mic, the request handed in as heard), and reads the log.
# Run it with Bluetooth headphones as the mic (lid closed) to cover headset mode.
#
# Needs dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`, then relaunch) and System Audio
# Recording for PixelZen. Zen speaks aloud and the requests use a little of your plan. Keep quiet while it runs.
# Usage: Scripts/duck-test.sh <music file>
set -uo pipefail
LOG="$HOME/.pixelzen/zen.log"
MUSIC="${1:?a music file to play underneath}"
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }

action() {
  ZEN_ACTION="$1" ZEN_KEY="${2:-}" ZEN_VALUE="${3:-}" osascript -l JavaScript -e '
ObjC.import("Foundation");
var env = $.NSProcessInfo.processInfo.environment;
var info = $.NSMutableDictionary.alloc.init;
info.setObjectForKey(env.objectForKey("ZEN_ACTION"), "action");
if (env.objectForKey("ZEN_KEY").js != "") info.setObjectForKey(env.objectForKey("ZEN_VALUE"), env.objectForKey("ZEN_KEY"));
$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
  "com.pixelzen.app.action", $(), info, true);' >/dev/null
}
# Seconds since midnight of a log line's time.
secs() { sed -E 's/^\[[0-9-]+ ([0-9]+):([0-9]+):([0-9.]+)\].*/\1 \2 \3/' | awk '{ printf "%.2f", $1*3600 + $2*60 + $3 }'; }
first() { print -r -- "$OUT" | grep -m1 -E "$1"; }

afplay -v 0.35 "$MUSIC" &
PLAYER=$!
trap "kill $PLAYER 2>/dev/null" EXIT
sleep 2
FAILED=0

# ending: "quiet" lets the follow-up window run out; "thanks" ends the conversation with a closer.
for ending in quiet thanks; do
  sleep 4
  START=$(wc -l < "$LOG")
  action talk
  sleep 2.5
  action heard text "In one short sentence, what is the capital of Japan?"
  for _ in {1..90}; do
    tail -n +"$((START + 1))" "$LOG" | grep -q "follow-up: listening" && break
    sleep 0.5
  done
  if [[ "$ending" == thanks ]]; then
    sleep 1.5
    action heard text "Thanks, that's all."
  fi
  # The conversation's end (the window runs out, or the closer), then other audio coming back after it.
  for _ in {1..60}; do
    tail -n +"$((START + 1))" "$LOG" | sed -nE '/listening: no speech|closer \[/,$p' \
      | grep -qE "ducking: other audio (restored|back with)" && break
    sleep 0.5
  done
  sleep 1
  OUT=$(tail -n +"$((START + 1))" "$LOG")
  echo "── ending: $ending"
  print -r -- "$OUT" | grep -E "ducking|audio: (capturing|mic released)|heard \[|closer|follow-up:|listening: no speech|tts: " | cut -c 13-190

  OPENED=$(first "audio: capturing" | secs)
  LOWERED=$(first "ducking: other audio lowered" | secs)
  BACK=$(print -r -- "$OUT" | sed -nE '/listening: no speech|closer \[/,$p' \
    | grep -m1 -E "ducking: other audio (restored|back with)" | secs)
  ENDED=$(first "listening: no speech|closer \[" | secs)
  RELEASED=$(print -r -- "$OUT" | grep "audio: mic released" | tail -1 | secs)
  if [[ -z "$LOWERED" ]]; then
    echo "FAIL: other audio was never lowered"; FAILED=1; continue
  fi
  printf "lowered %.1f s after the mic opened; " $((LOWERED - OPENED))
  # Lowered once for the whole conversation: never back up between your question and the answer.
  UPS=$(print -r -- "$OUT" | sed -nE '/ducking: other audio lowered/,/listening: no speech|closer \[/p' \
    | grep -cE "ducking: other audio (restored|back with)")
  (( UPS > 0 )) && { echo; echo "FAIL: other audio came back up mid-conversation"; FAILED=1; }
  if [[ -z "$BACK" || -z "$ENDED" ]]; then
    echo; echo "FAIL: other audio didn't come back after the conversation"; FAILED=1; continue
  fi
  printf "back %.1f s after the conversation ended" $((BACK - ENDED))
  [[ -n "$RELEASED" ]] && printf " (mic let go after %.1f s)" $((RELEASED - ENDED))
  echo
  (( BACK - ENDED > 4 )) && { echo "FAIL: other audio took too long to come back"; FAILED=1; }
  print -r -- "$OUT" | grep -E "ducking: other audio (restored|back with)" | tail -1 | grep -q "nothing playing" \
    && { echo "FAIL: the tap heard no music (was it lowered at all?)"; FAILED=1; }
  # Lowering in headset mode mustn't silence the headset's mic (1.0.7): the follow-up window still hears sound.
  if [[ "$ending" == quiet ]] && ! print -r -- "$OUT" | grep -q "listening: no speech in .* (signal live"; then
    echo "FAIL: the mic wasn't live in the follow-up window"; FAILED=1
  fi
done
(( FAILED )) && { echo "FAILED"; exit 1; }
echo "OK: lowered for the whole conversation and back right after it"
