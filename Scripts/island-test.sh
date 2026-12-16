#!/bin/zsh
# The camera-island MacBook Pro without one (FOUNDATION-PLAN §12, TESTING.md §4), in the running PixelZen. The dev hook
# `cameraIsland` makes every screen play the 16-inch's camera island at its measured size (a 59-point slot in the menu
# bar, a 58 × 31 point capsule 8.5 points under the top edge), with a stand-in for Apple's capsule over the camera in
# a window above Zen's, as Apple's is. Each row checks the log and where Zen's windows are (dev hooks `screens` and
# `islandFrames`):
#
#   this Mac          how Zen sees the real screen: the line to read first on a Mac it hasn't been tried on
#   at rest           on a notch, Zen's black is the notch itself: nothing beside it in the menu bar (on a camera
#                     island, the camera alone; with neither, nothing)
#   the island        the screen reads as a camera island: the capsule 58 × 31 at 8.5, the slot 59
#   resting           at rest, the camera alone: 58 wide, centred, grown 2 points up (6.5 under the top edge)
#   stand-in          Apple's capsule over the camera, above Zen's windows
#   working           a task's pill, centred on the camera, its wings 8 points clear of it either side (gap 74)
#   Apple's capsule   an app has the microphone open: the wings move out 40 points each side (gap 154), and back
#   open              the island opens 6 points under the top edge, its content under the camera's floor (39.5)
#   touch             a screen that takes touch: the touch target covers the working pill, and goes with it
#   a tap             a tap on the pill's wing opens Zen through the touch target (a real click, the click self-test)
#   Apple's tap       a tap on the camera goes to Apple's island, and Zen stays shut
#   after             with the simulation off, the screen reads as it did and nothing is left over the camera
#
# Waits until the Mac has been idle for 30 s and stops if someone uses it (its own clicks aside). Puts back the
# simulation, the task, Zen on the desktop and the app in front, even when stopped. Moves the pointer for the two
# taps: don't touch the mouse for those 10 seconds. Silent. Takes about 40 seconds.
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch), with Accessibility granted to it (the click self-test posts real clicks).
# Usage: Scripts/island-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
CONFIG="$HOME/.pixelzen/config.json"
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build."
  exit 1
}
WORK="$(mktemp -d -t zen-island)"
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
zen() { post com.pixelzen.app.action "{\"action\": \"$1\"${2:+, $2}}"; }  # action, more of the userInfo
set_config() { zen setConfig "\"json\": $(quoted "$1")"; }
written() {  # action [more of the userInfo]: what the dev hook wrote to its {out} file
  local out="$WORK/$1.txt"
  rm -f "$out"
  zen "$1" "\"out\": \"$out\"${2:+, $2}"
  for _ in {1..30}; do [[ -s "$out" ]] && break; sleep 0.1; done
  cat "$out" 2>/dev/null
}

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
state() {  # what the dev hook `state` logs now: "state=idle task=idle … bar=hidden"
  local before=$START
  mark
  zen state
  await "dev state: " 3 && line "dev state: " | sed 's/^dev state: //'
  START=$before
}

# The island's windows now (dev hook `islandFrames`), and a check over them: in `holds`, r, o, t and s are the resting
# pill, the open island, the touch target and the stand-in as (x, y, width, height) or None; gap is the room the pill
# keeps around the camera; sx, sy, sw, sh the screen; inset where open content starts.
FRAMES=""
frames() { FRAMES=$(written islandFrames); }
holds() {
  [[ "$(python3 -I - "$FRAMES" "$1" <<'PY'
import re, sys
line, test = sys.argv[1], sys.argv[2]
def rect(name):
    m = re.search(name + r" (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+)", line)
    return tuple(float(v) for v in m.groups()) if m else None
def number(name):
    m = re.search(name + r" (-?[\d.]+)", line)
    return float(m.group(1)) if m else float("nan")
r, o, t, s = rect("resting"), rect("open"), rect("touch"), rect("stand-in")
sx, sy, sw, sh = rect("screen") or (0, 0, 0, 0)
gap, inset = number("gap"), number("inset")
near = lambda a, b: abs(a - b) < 0.6
mid = lambda f: f[0] + f[2] / 2
top = lambda f: sy + sh - (f[1] + f[3])  # from the screen's top edge down to the window's top
try:
    print("yes" if eval(test) else "no")
except Exception as error:
    print(f"no ({error})")
PY
)" == yes ]]
}
show() { print -r -- "$FRAMES" | sed 's/ · inset.*//'; }  # the frames, for a failed row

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
front_id() { lsappinfo info -only bundleid "$(lsappinfo front)" | sed -n 's/.*"CFBundleIdentifier"="\(.*\)".*/\1/p'; }

FAILED=0
ok() { print -r -- "  ✔ $1"; }
fail() { print -r -- "  ✘ $1"; FAILED=1; }

NOW=$(state)
[[ "$NOW" == "state=idle task=idle"*"tasks=0"*"paused=false"*"bar=hidden"* ]] || {
  echo "Zen is busy, paused or showing something (${NOW:-no answer}): try again when it's free"
  rm -rf "$WORK"
  exit 1
}
PET=$(python3 -I -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1])).get("pet", {}).get("enabled", False)))' "$CONFIG")
FRONT=""
restore() {
  zen cameraIsland '"on": "0"'
  zen task '"job": "tisland", "status": "gone"'
  zen island '"open": "0"'
  set_config "{\"pet\": {\"enabled\": $PET}}"
  [[ -n "$FRONT" && "$(front_id)" != "$FRONT" ]] && open -b "$FRONT" 2>/dev/null
  rm -rf "$WORK"
}
trap restore EXIT

wait_idle 30 || { echo "The Mac is in use: try again when it's free"; exit 1; }
STARTED=$SECONDS
FRONT=$(front_id)
# Zen out on the desktop puts the resting pill away: it goes back in for the test.
[[ $PET == true ]] && { set_config '{"pet": {"enabled": false}}'; sleep 2.5; }

echo "→ This Mac"
REAL=$(written screens | head -1)
if [[ -n "$REAL" && "$REAL" != *simulated* ]]; then ok "$REAL"; else fail "the screen: ${REAL:-no answer}"; fi
NOTCH=$(sed -n 's/.* notch \([0-9.]*\)×\([0-9.]*\).*/\1/p' <<< "$REAL")
CAMERA=$(sed -n 's/.* camera island · pill \([0-9.]*\)×.*/\1/p' <<< "$REAL")
frames
if [[ "$REAL" == *" no notch "* ]]; then
  holds 'r is None' && ok "at rest: nothing drawn (no notch to grow out of)" || fail "at rest: $(show)"
elif [[ -n "$CAMERA" ]]; then
  holds "r is not None and r[2] <= $CAMERA + 0.5 and near(mid(r), sx + sw / 2)" \
    && ok "at rest: the camera alone, ${CAMERA} wide" || fail "at rest, wider than the camera: $(show)"
elif [[ -n "$NOTCH" ]]; then
  holds "r is not None and r[2] <= $NOTCH + 0.5 and near(mid(r), sx + sw / 2) and near(top(r), 0)" \
    && ok "at rest: the black is the notch itself, ${NOTCH} wide, nothing beside it" \
    || fail "at rest, wider than the ${NOTCH}-point notch or off it: $(show)"
fi

echo "→ The island (simulated)"
stop_if_someone_is_here
mark
zen cameraIsland '"on": "1", "busy": "0"'
await "dev cameraIsland: on" 3
SIM=$(written screens | head -1)
[[ "$SIM" == *"camera island · pill 58×31 at 8.5 · slot 59 "*"simulated"* ]] \
  && ok "the screen reads as a camera island: pill 58×31 at 8.5, slot 59" || fail "the island: ${SIM:-no answer}"
sleep 0.5
frames
holds 'r is not None and near(r[2], 58) and near(r[3], 33) and near(top(r), 6.5) and near(mid(r), sx + sw / 2)' \
  && ok "resting: the camera alone, 58 × 33 from 6.5 under the top edge, centred" || fail "resting: $(show)"
holds 's is not None and near(s[2], 58) and near(s[3], 31) and near(top(s), 8.5) and near(mid(s), sx + sw / 2)' \
  && ok "stand-in for Apple's capsule: 58 × 31, 8.5 under the top edge" || fail "stand-in: $(show)"
holds 't is None' && ok "no touch target on a screen without touch" || fail "touch target without touch: $(show)"

echo "→ Working"
stop_if_someone_is_here
mark
zen task '"job": "tisland", "name": "Island test", "status": "running"'
await "dev task: tisland [Island test] running" 3
sleep 1
frames
holds 'r is not None and r[2] > 200 and near(mid(r), mid(s)) and near(top(r), 6.5) and near(gap, 74)' \
  && ok "the working pill: centred on the camera, its wings 8 points clear of it (gap 74)" || fail "working: $(show)"
holds 'r is not None and r[0] > sx and r[0] + r[2] < sx + sw' && ok "  and all of it on screen" || fail "off screen: $(show)"

stop_if_someone_is_here
mark
zen cameraIsland '"on": "1", "busy": "1"'
await "island: room for Apple's capsule beside the camera" 4 \
  && ok "an app has the microphone open: room for Apple's capsule" \
  || fail "Apple's capsule: $(since | grep -F 'island:' | tail -1 | sed 's/^\[[^]]*\] //')"
sleep 0.6
frames
holds 'near(gap, 154) and near(mid(r), mid(s))' && ok "  the wings move out 40 points each side (gap 154)" \
  || fail "  gap with Apple's capsule: $(show)"
mark
zen cameraIsland '"on": "1", "busy": "0"'
await "island: Apple's capsule is gone" 4 && ok "  and back when it's gone" \
  || fail "  Apple's capsule gone: $(since | grep -F 'island:' | tail -1 | sed 's/^\[[^]]*\] //')"
sleep 0.6
frames
holds 'near(gap, 74)' && ok "  gap 74 again" || fail "  gap after: $(show)"

echo "→ Open"
stop_if_someone_is_here
mark
zen island '"open": "1"'
await "island: open" 3
sleep 0.8
frames
holds 'o is not None and near(top(o), 6) and near(inset, 39.5) and near(mid(o), mid(s))' \
  && ok "it opens 6 points under the top edge, its content from 39.5 (under the camera's floor)" \
  || fail "open: $(show) · $(sed 's/.*· inset/inset/' <<< "$FRAMES")"
zen island '"open": "0"'
sleep 0.8

echo "→ Touch"
stop_if_someone_is_here
mark
zen cameraIsland '"on": "1", "busy": "0", "touch": "1"'
await "island: touch target over the pill" 3 && ok "a screen that takes touch: the touch target comes up" \
  || fail "touch target: $(since | grep -F 'island:' | tail -1 | sed 's/^\[[^]]*\] //')"
sleep 0.3
frames
holds 't is not None and r is not None and all(near(a, b) for a, b in zip(t, r))' \
  && ok "  over the working pill exactly" || fail "  touch target: $(show)"
mark
zen task '"job": "tisland", "status": "gone"'
await "island: touch target away" 3 && ok "  and away with the pill" || fail "  touch target stayed: $(show)"
zen cameraIsland '"on": "0"'
sleep 0.5

echo "→ Taps (real clicks: don't touch the mouse)"
stop_if_someone_is_here
mark
zen clickTest '"only": "camera island"'
if await "clicktest: done" 30; then
  RESULT=$(line "clicktest: done" | sed 's/.*clicktest: done · //')
  [[ "$RESULT" == *"camera island tap opens island: ok"* ]] && logged "island: opened by a tap on the pill" \
    && ok "a tap on the pill's wing opens Zen, through the touch target" \
    || fail "a tap: $RESULT · $(since | grep -E 'island: (opened|open)' | tail -2 | sed 's/^\[[^]]*\] //' | tr '\n' ' ')"
  APPLE=$(since | sed -n "/clicktest: camera island tap opens island →/,\$p" | tail -n +2)
  [[ "$RESULT" == *"camera island keeps Apple's click: ok"* ]] && [[ "$APPLE" != *"island: open"* ]] \
    && ok "a tap on the camera goes to Apple's island: Zen stays shut" || fail "Apple's tap: $RESULT"
else
  fail "the click self-test didn't finish: $(since | grep -F clicktest | tail -1 | sed 's/^\[[^]]*\] //')"
fi
# The test's own clicks count as someone's: the watch starts again from here.
STARTED=$SECONDS

echo "→ After"
sleep 0.5
AFTER=$(written screens | head -1)
[[ "$AFTER" == "$REAL" ]] && ok "the screen reads as it did" || fail "the screen now: $AFTER"
frames
holds 's is None and t is None' && ok "nothing left over the camera" || fail "left over: $(show)"
NOW=$(state)
[[ "$NOW" == "state=idle task=idle"*"tasks=0"* ]] && ok "Zen idle, no tasks" || fail "Zen after: $NOW"

(( FAILED )) && { echo "Some rows failed"; exit 1; }
echo "All rows passed"
