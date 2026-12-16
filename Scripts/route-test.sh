#!/bin/zsh
# Checks that Zen says every reply to the end with Bluetooth headphones as the mic (docs/zen/CUT-OFF-PLAN.md, round 2),
# in the running PixelZen. Each turn listens on the real mic (the "talk" action), then takes the request as heard (the
# "heard" action), so it runs as a spoken turn: the headset's mic held through the reply, the follow-up window after it.
# The log must show the mic kept until the turn is over, and the reply played to the end, not cut off.
# Zen speaks aloud, and the requests use a little of your plan.
#
# Needs dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`, then relaunch) and Bluetooth headphones
# as the mic (lid closed, or chosen in Settings). Keep quiet while it runs: what the mic hears can end a turn.
# Usage: Scripts/route-test.sh [--no-interrupt]
#   --no-interrupt: with Settings → Interrupt by voice off, as 1.0.14 was once it turned listening while speaking off.
# For the speaker on its own (the output changing mid-reply), see `PixelZen --route-test` (src/swift/app/route-test.swift).
set -uo pipefail
LOG="$HOME/.pixelzen/zen.log"
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build (./build.sh: releases have none)."
  exit 1
}

# action <name> [key value]: a menu action, the way Scripts/mic-test.sh sends one.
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

if [[ "${1:-}" == "--no-interrupt" ]]; then
  action setConfig json '{"isInterruptByVoiceEnabled": false}'
  trap "action setConfig json '{\"isInterruptByVoiceEnabled\": true}'" EXIT
  echo "Interrupt by voice: off (back on when this ends)"
fi

REQUESTS=(
  "In two sentences, what is the moon made of?"
  "Give me three quick tips for sleeping better, one short sentence each."
)
FAILED=0
for request in "${REQUESTS[@]}"; do
  sleep 3
  START=$(wc -l < "$LOG")
  action talk
  sleep 2.5  # the headset goes into call mode
  action heard text "$request"
  # The reply, then the follow-up window closing (nothing is said in it).
  for _ in {1..120}; do
    tail -n +"$((START + 1))" "$LOG" | grep -qE "listening: no speech|follow-up: skipped|state: speaking.*-> idle" && break
    sleep 0.5
  done
  OUT=$(tail -n +"$((START + 1))" "$LOG")
  echo "── $request"
  print -r -- "$OUT" | grep -E "audio: |heard \[|tts: |barge-in|follow-up:|reply|turn [0-9]" | cut -c 26-200
  TTS=$(print -r -- "$OUT" | grep -E "tts: [0-9]+ part" | tail -1)
  if [[ -z "$TTS" ]]; then
    echo "FAIL: no reply was spoken"
    FAILED=1
    continue
  fi
  # "tts: 2 part(s), 12.2 s of audio, 2 heard to the end, over 12.6 s": every part heard, over at least its length.
  read -r PARTS AUDIO HEARD OVER <<< "$(print -r -- "$TTS" | sed -E 's/.*tts: ([0-9]+) part\(s\), ([0-9.]+) s of audio, ([0-9]+) heard to the end, over ([0-9.]+) s.*/\1 \2 \3 \4/')"
  if [[ "$HEARD" != "$PARTS" ]] || (( OVER + 0.5 < AUDIO )); then
    echo "FAIL: the reply was cut short ($HEARD of $PARTS parts, $OVER s for $AUDIO s of audio)"
    FAILED=1
  fi
  # The headset's mic stays open from the request through the reply: letting it go mid-turn switches the headset's
  # mode, which delays the reply's first word and changes the output under Zen's voice.
  if print -r -- "$OUT" | sed -n '1,/tts: [0-9]* part/p' | grep -q "audio: mic released"; then
    echo "FAIL: the mic was let go before the reply ended"
    FAILED=1
  fi
  print -r -- "$OUT" | grep -q "playing again" && echo "note: the output changed mid-reply; Zen played the sentence again"
done
(( FAILED )) && { echo "FAILED"; exit 1; }
echo "OK: every reply was said to the end, with the mic kept through it"
