#!/bin/zsh
# The guide ring (SHOW-ME-PLAN §2b), in the running PixelZen. Each row prints OK or what went wrong:
#
#   shown          the `ring` dev hook shows a ring around a frame; `ringFrame` reports a panel that contains it,
#                  within the 600×400 size limit, and `guide: ring shown` is logged
#   click-through  a click at the ring's centre reaches the window under it (the window comes to the front)
#   not captured   a whole-screen `screencapture` has the same pixels at the ring's edge with and without the ring
#                  (sharingType none), so neither Zen's screenshots nor screen sharing see it
#   reduce motion  with Reduce Motion on, `guide: ring shown (reduced motion)` (skipped unless it's already on)
#   cpu            PixelZen's CPU with one still ring, sampled for 20 s: under 1%
#   ended          w=0 ends it: `ringFrame` says none, and CPU is back under 0.5% within 2 s
#   boards         the ring drawn into PNGs (light/dark × white/black/photo) in a folder printed at the end, to look at
#
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch) and Screen Recording for the Terminal (for screencapture). Takes about 40 seconds. Opens a Finder window.
# Usage: Scripts/ring-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
PID=$(pgrep -x PixelZen | head -1)
[[ -n "$PID" ]] || { echo "PixelZen isn't running"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build."
  exit 1
}
WORK="$(mktemp -d -t zen-ring)"
POST="$WORK/post.js"
cat > "$POST" <<'JS'
function run(argv) {
  ObjC.import("Foundation")
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    argv[0], $(), $(JSON.parse(argv[1])), true)
}
JS
post() { osascript -l JavaScript "$POST" "$1" "$2" >/dev/null; }
zen() { post com.pixelzen.app.action "{\"action\": \"$1\"${2:+, $2}}"; }
mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
since() { tail -n +"$((START + 1))" "$LOG"; }
await() {
  local tries=$(( ${2:-5} * 10 ))
  for _ in $(seq $tries); do [[ -n "$(since | grep -F -- "$1")" ]] && return 0; sleep 0.1; done
  return 1
}
FAILS=0
ok() { echo "OK    $1"; }
bad() { echo "FAIL  $1: $2"; FAILS=$((FAILS + 1)); }
cpu() {  # average %CPU of PixelZen over $1 seconds
  local total=0 n=0 v
  for _ in $(seq "$1"); do
    v=$(ps -o %cpu= -p "$PID" | tr -d ' ')
    total=$(echo "$total + ${v:-0}" | bc); n=$((n + 1)); sleep 1
  done
  echo "scale=2; $total / $n" | bc
}
ring_frame() { rm -f "$WORK/frame"; zen ringFrame "\"out\": \"$WORK/frame\""; for _ in {1..30}; do [[ -s "$WORK/frame" ]] && break; sleep 0.1; done; cat "$WORK/frame" 2>/dev/null; }

# A Finder window at a known place to ring something in.
osascript -e 'tell application "Finder" to make new Finder window to (path to downloads folder)' \
  -e 'tell application "Finder" to set bounds of front window to {200, 200, 900, 700}' >/dev/null
sleep 1
X=300; Y=320; W=120; H=28

# shown
mark
zen ring "\"x\": \"$X\", \"y\": \"$Y\", \"w\": \"$W\", \"h\": \"$H\", \"caption\": \"Ring test\""
if await "guide: ring shown" 3; then
  read -r PX PY PW PH <<< "$(ring_frame)"
  if [[ -n "${PX:-}" && $PX -le $X && $PY -le $Y && $((PX + PW)) -ge $((X + W)) && $((PY + PH)) -ge $((Y + H)) && $PW -le 600 && $PH -le 400 ]]; then
    ok "shown ($PX $PY $PW $PH around $X $Y $W $H)"
  else
    bad "shown" "panel ${PX:-?} ${PY:-?} ${PW:-?} ${PH:-?} doesn't hold $X $Y $W $H within 600×400"
  fi
else
  bad "shown" "no 'guide: ring shown' in the log"
fi

# not captured: the ring's top edge (6 pt outside the frame) looks the same with and without it.
screencapture -x -R"$((X - 10)),$((Y - 10)),$((W + 20)),$((H + 20))" "$WORK/with.png"
zen ring "\"w\": \"0\", \"h\": \"0\""
sleep 0.6
screencapture -x -R"$((X - 10)),$((Y - 10)),$((W + 20)),$((H + 20))" "$WORK/without.png"
if python3 - "$WORK/with.png" "$WORK/without.png" <<'PY'
import sys, subprocess, tempfile, os
def raw(p):
    out = tempfile.mktemp(suffix='.bmp')
    subprocess.run(['sips', '-s', 'format', 'bmp', p, '--out', out], capture_output=True)
    data = open(out, 'rb').read(); os.remove(out); return data[54:]
sys.exit(0 if raw(sys.argv[1]) == raw(sys.argv[2]) else 1)
PY
then ok "not captured (pixels identical with and without the ring)"
else bad "not captured" "the ring shows in a screen capture: $WORK/with.png vs $WORK/without.png"
fi

# click-through: put TextEdit in front, ring part of the Finder window, click there: Finder comes to the front.
zen ring "\"x\": \"$X\", \"y\": \"$Y\", \"w\": \"$W\", \"h\": \"$H\", \"caption\": \"Ring test\""
sleep 0.5
# With Stage Manager on, TextEdit would take the stage and send the Finder window to the strip, so the front window is
# a second Finder window there, and the click must bring the ringed one back to the front.
STAGE=$(defaults read com.apple.WindowManager GloballyEnabled 2>/dev/null || echo 0)
RINGED=$(osascript -e 'tell application "Finder" to return id of front Finder window' 2>/dev/null)
if [[ "$STAGE" == 1 ]]; then
  OTHER=$(osascript -e 'tell application "Finder" to set w to make new Finder window to (path to home folder)' \
    -e 'tell application "Finder" to set bounds of w to {1000, 200, 1300, 400}' -e 'tell application "Finder" to return id of w')
  sleep 0.8
  # Stage Manager may rearrange the stage as the window opens: the ringed window goes back under the ring.
  osascript -e "tell application \"Finder\" to set bounds of Finder window id $RINGED to {200, 200, 900, 700}" >/dev/null 2>&1
  osascript -e "tell application \"Finder\" to set index of Finder window id $OTHER to 1" >/dev/null 2>&1
else
  osascript -e 'tell application "TextEdit" to activate' >/dev/null 2>&1
  osascript -e 'tell application "TextEdit" to set bounds of front window to {1000, 200, 1300, 400}' >/dev/null 2>&1
fi
sleep 0.6
swift -e 'import CoreGraphics
let p = CGPoint(x: '"$((X + W / 2))"', y: '"$((Y + H / 2))"')
for t in [CGEventType.leftMouseDown, .leftMouseUp] {
  CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}' 2>/dev/null
sleep 0.6
FRONT=$(osascript -e 'tell application "System Events" to name of first process whose frontmost is true')
if [[ "$STAGE" == 1 ]]; then
  TOP=$(osascript -e 'tell application "Finder" to return id of front Finder window' 2>/dev/null)
  osascript -e "tell application \"Finder\" to close Finder window id $OTHER" >/dev/null 2>&1
  [[ "$FRONT" == Finder && "$TOP" == "$RINGED" ]] && ok "click-through (the click reached the ringed Finder window)" \
    || bad "click-through" "front: $FRONT, window $TOP (wanted $RINGED)"
else
  [[ "$FRONT" == "Finder" ]] && ok "click-through (the click reached Finder)" || bad "click-through" "front app is $FRONT, not Finder"
fi

# reduce motion
if [[ "$(defaults read com.apple.universalaccess reduceMotion 2>/dev/null || echo 0)" == "1" ]]; then
  mark; zen ring "\"x\": \"$X\", \"y\": \"$Y\", \"w\": \"$W\", \"h\": \"$H\", \"caption\": \"Still\""
  await "guide: ring shown (reduced motion)" 3 && ok "reduce motion" || bad "reduce motion" "no reduced-motion line"
else
  echo "SKIP  reduce motion (Reduce Motion is off; turn it on in System Settings → Accessibility → Display to check)"
fi

# cpu with one still ring
sleep 2
C=$(cpu 20)
(( $(echo "$C < 1" | bc) )) && ok "cpu with a still ring ($C%)" || bad "cpu with a still ring" "$C% (limit 1%)"

# ended
zen ring "\"w\": \"0\", \"h\": \"0\""
sleep 0.5
F=$(ring_frame)
[[ "$F" == "none" ]] && ok "ended (no ring)" || bad "ended" "ringFrame says $F"
sleep 2
C=$(cpu 5)
(( $(echo "$C < 0.5" | bc) )) && ok "idle after ($C%)" || bad "idle after" "$C% (limit 0.5%)"

# boards
BOARDS="$WORK/boards"; mkdir -p "$BOARDS"
for appearance in light dark; do
  for bg in white black photo; do
    zen ring "\"x\": \"60\", \"y\": \"60\", \"w\": \"52\", \"h\": \"30\", \"caption\": \"FileVault switch\", \"shape\": \"switch\", \"appearance\": \"$appearance\", \"bg\": \"$bg\", \"out\": \"$BOARDS/$appearance-$bg.png\""
  done
done
sleep 1
echo "Boards: $BOARDS ($(ls "$BOARDS" | wc -l | tr -d ' ') images)"

osascript -e 'tell application "TextEdit" to quit saving no' >/dev/null 2>&1
osascript -e 'tell application "Finder" to close front window' >/dev/null 2>&1
(( FAILS == 0 )) && echo "All ring checks passed." || { echo "$FAILS failed."; exit 1; }
