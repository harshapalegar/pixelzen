#!/bin/zsh
# Checks that Zen hears you, not the video the Mac is playing (docs/zen/HEARING-THE-MAC.md, "Taking it out as you
# speak"), on the real mic and speakers. afplay plays a talking "video" (made with `say`) while Zen itself plays a
# spoken request, so the request isn't in what the tap records, as with your own voice. Each case is a real listen
# (the talk key held for a few seconds, or hands-free, ending at a pause); nothing goes to the AI. The score is the
# words Zen got wrong against the request (0 = all right) and, hands-free, how long after the request it ended.
# Needs: a local build (./build.sh) running, System Audio Recording granted, Parakeet loaded, the lid open, the sound
# on the Mac's speakers at your usual volume, and quiet in the room. Takes about three minutes.
# Usage: Scripts/echo-test.sh [--background <audio file>]   --background: play your own file (music, a podcast)
#   instead of the talking video.
set -uo pipefail
LOG="$HOME/.pixelzen/zen.log"
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
BACKGROUND=""
if [[ "${1:-}" == "--background" ]]; then
  BACKGROUND="${2:?a file to play}"
  [[ -f "$BACKGROUND" ]] || { echo "No such file: $BACKGROUND"; exit 2; }
fi
TMP=$(mktemp -d -t zen-echotest)
PLAYER=0
cleanup() {
  (( PLAYER )) && kill $PLAYER 2>/dev/null
  post "{action: 'echo', on: '1'}" 2>/dev/null
  rm -rf "$TMP"
}
trap cleanup EXIT

post() {
  osascript -l JavaScript -e '
ObjC.import("Foundation");
$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
  "com.pixelzen.app.action", $(), $('"$1"'), true);' >/dev/null
}

voice() { say -v "$1" -o "$2" "$3" 2>/dev/null || say -o "$2" "$3"; }

echo "Making the audio…"
if [[ -z "$BACKGROUND" ]]; then
  BACKGROUND="$TMP/video.aiff"
  voice Daniel "$BACKGROUND" "Good evening. Engineers say the new sea walls should hold through the storm season, \
though residents remain worried. In the city, traffic was slow all afternoon after a lorry broke down on the main \
bridge. Meanwhile, the local football club has signed a new striker, and fans are already queueing for tickets. \
Scientists have also found a new species of frog in the hills, bright orange and no bigger than a thumbnail. And \
finally, the weather: a cold night ahead, with frost in the valleys and sunshine returning by the weekend."
fi
REQUESTS=(
  "Rishi|Can you open my calendar and tell me what my next meeting is?"
  "Samantha|Set a timer for fifteen minutes and remind me to call my mother."
  "Rishi|What is the weather like in Bangalore tomorrow morning?"
  "Samantha|Search YouTube for the latest cricket highlights from yesterday."
)
for i in {1..${#REQUESTS}}; do
  voice "${REQUESTS[$i]%%|*}" "$TMP/request$i.aiff" "${REQUESTS[$i]#*|}"
done

seconds_of() { afinfo "$1" | awk '/estimated duration/ { print $3 }'; }

# Word errors of what was heard against what was said, out of the words said.
score() {
  python3 -I -c '
import re, sys
words = lambda s: re.sub(r"[^a-z0-9 ]", " ", s.lower().replace("-", " ").replace("15", "fifteen")).split()
r, h = words(sys.argv[1]), words(sys.argv[2])
d = list(range(len(h) + 1))
for i in range(1, len(r) + 1):
    prev, d[0] = d[0], i
    for j in range(1, len(h) + 1):
        prev, d[j] = d[j], min(d[j] + 1, d[j - 1] + 1, prev + (r[i - 1] != h[j - 1]))
print(f"{d[len(h)] / max(1, len(r)):.2f}")' "$1" "$2"
}

FAILED=0
# run <name> <push 1|0> <request n> <background: before|late|none> <speak at, s> <echo 1|0> [<must pass 1|0>]
run() {
  local name="$1" push="$2" n="$3" bg="$4" at="$5" echo_on="$6" must="${7:-1}"
  local request="${REQUESTS[$n]#*|}" length=$(seconds_of "$TMP/request$n.aiff")
  post "{action: 'echo', on: '$echo_on'}"
  sleep 0.8
  if [[ "$bg" == before ]]; then afplay "$BACKGROUND" & PLAYER=$!; sleep 1.5; fi
  local start=$(wc -l < "$LOG") seconds=$(( at + length + 1.6 ))
  post "{action: 'liveTest', push: '$push', seconds: '$seconds', near: '$TMP/request$n.aiff', nearAt: '$at', nearVolume: '1'}"
  if [[ "$bg" == late ]]; then sleep 2; afplay "$BACKGROUND" & PLAYER=$!; fi
  local lines=""
  for _ in {1..120}; do
    lines=$(tail -n +"$((start + 1))" "$LOG" | sed 's/^\[[^]]*\] //')
    print -r -- "$lines" | grep -q "^hear test: heard" && break
    sleep 0.3
  done
  (( PLAYER )) && { kill $PLAYER 2>/dev/null; wait $PLAYER 2>/dev/null; PLAYER=0; }
  local heard=$(print -r -- "$lines" | grep -m1 "^hear test: heard" | sed -E 's/^hear test: heard \[[^]]*\]: ?//')
  local ended=$(print -r -- "$lines" | grep -m1 "^hear test: ended after" | sed -E 's/^hear test: ended after ([0-9.]+) s.*/\1/')
  if [[ -z "$heard$ended" ]]; then
    echo "No result: is a local build of PixelZen (./build.sh) running? Releases have no dev hooks."
    exit 1
  fi
  local errors=$(score "$request" "$heard")
  local over=$(printf "%.1f" $(( ${ended:-0} - at - length )))
  local verdict="PASS"
  if (( errors > 0.25 )) || [[ "$push" == 0 && ( -z "$ended" || $(( over > 3.0 )) == 1 ) ]]; then
    verdict=$([[ "$must" == 1 ]] && echo FAIL || echo "info")
    [[ "$must" == 1 ]] && FAILED=1
  fi
  printf "%-5s %-44s errors %s%s\n" "$verdict" "$name" "$errors" "$([[ "$push" == 0 ]] && echo ", ended ${over} s after")"
  print -r -- "      heard: \"$heard\""
  print -r -- "$lines" | grep -E "^echo: " | tail -2 | sed 's/^/      /' | cut -c1-170
  sleep 4
}

run "quiet room, holding the key" 1 1 none 1.0 1
run "quiet room, hands-free" 0 2 none 1.0 1
run "video playing, holding the key" 1 3 before 1.0 1
run "video playing, hands-free" 0 4 before 1.0 1
run "video playing, speaking at once, hands-free" 0 2 before 0.2 1
run "the video starts as you speak, hands-free" 0 1 late 1.0 1
run "video playing, hands-free, echo cancelling off" 0 4 before 1.0 0 0
exit $FAILED
