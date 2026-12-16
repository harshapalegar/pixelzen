#!/bin/zsh
# "Zen draws" sketches (SKETCH-PLAN §1), in the running PixelZen, over a fixture window of real buttons. The shapes go
# through the dev `control` hook exactly as the brain's `sketch` tool sends them. Each row prints OK or what went wrong:
#
#   draw           a circle, an underline, an arrow and a number on the fixture's buttons: four `sketch: shape i
#                  revealed` lines, and `canvasFrames` holds four sketch ids, each on screen near its button
#   not captured   a screen capture of the buttons with the sketch up equals one after it ends (sketches stay out of
#                  Zoom, Meet, QuickTime and ⇧⌘5 unless "Show Zen's drawings in screen sharing" is on)
#   follows        the fixture moves its window 120 pt right: every sketch frame moves with it
#   escape         Esc: `sketch: ended (escape)`, and the canvas is empty after the fade
#   saved          a new sketch file under ~/.pixelzen/threads/*/sketches/ (skipped when no thread was open)
#   refusals       an element number that isn't in the list, and nine shapes, are both refused with nothing drawn
#   idle after     PixelZen under 0.5% with nothing drawn
#   engine         (with --engine) a real spoken request about the fixture: shapes revealed on sentences of the reply
#
# Needs a local build (./build.sh) running with dev hooks on, Accessibility for it and Screen Recording for the
# Terminal (screencapture). Presses Esc and moves windows: waits for an idle Mac. Takes about 40 s (+30 s with
# --engine, which costs one request to the chosen engine).
# Usage: Scripts/sketch-test.sh [--engine]
set -uo pipefail
cd "$(dirname "$0")/.."
ENGINE=0; [[ "${1:-}" == --engine ]] && ENGINE=1
LOG="$HOME/.pixelzen/zen.log"
PID=$(pgrep -x PixelZen | head -1)
[[ -n "$PID" ]] || { echo "PixelZen isn't running"; exit 1; }
WORK="$(mktemp -d -t zen-sketch)"
POST="$WORK/post.js"
cat > "$POST" <<'JS'
function run(argv) {
  ObjC.import("Foundation")
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    argv[0], $(), $(JSON.parse(argv[1])), true)
}
JS
zen() { osascript -l JavaScript "$POST" com.pixelzen.app.action "{\"action\": \"$1\"${2:+, $2}}" >/dev/null; }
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
skip() { echo "SKIP  $1: $2"; }
cpu() {
  local total=0 n=0 v
  for _ in $(seq "$1"); do v=$(ps -o %cpu= -p "$PID" | tr -d ' '); total=$(echo "$total + ${v:-0}" | bc); n=$((n + 1)); sleep 1; done
  echo "scale=2; $total / $n" | bc
}
# control JSON: runs one ControlAction in the app and prints its result file.
control() {
  local out; out=$(mktemp "$WORK/control-XXXXXX"); rm -f "$out"
  osascript -l JavaScript "$POST" com.pixelzen.app.action \
    "$(python3 -c 'import json,sys; print(json.dumps({"action": "control", "json": sys.argv[1], "out": sys.argv[2]}))' "$1" "$out")" >/dev/null
  for _ in {1..80}; do [[ -s "$out" ]] && break; sleep 0.1; done
  cat "$out" 2>/dev/null
}
# canvas: the sketch ids on screen now, one per line as "id x y width height".
canvas() {
  rm -f "$WORK/canvas"; zen canvasFrames "\"out\": \"$WORK/canvas\""
  for _ in {1..30}; do [[ -s "$WORK/canvas" ]] && break; sleep 0.1; done
  python3 - "$WORK/canvas" <<'PY'
import json, sys
try: shown = json.load(open(sys.argv[1]))
except Exception: shown = {}
for key, r in sorted(shown.items()):
    if key.startswith("sketch."): print(key, int(r["x"]), int(r["y"]), int(r["width"]), int(r["height"]))
PY
}
esc() { swift_key 53; }
swift_key() {
  [[ -x "$WORK/key" ]] || {
    printf '%s\n' 'import CoreGraphics' 'import Foundation' 'let s = CGEventSource(stateID: .hidSystemState)' \
      'let k = CGKeyCode(CommandLine.arguments[1])!' \
      'CGEvent(keyboardEventSource: s, virtualKey: k, keyDown: true)?.post(tap: .cghidEventTap)' \
      'usleep(30_000)' 'CGEvent(keyboardEventSource: s, virtualKey: k, keyDown: false)?.post(tap: .cghidEventTap)' \
      > "$WORK/key.swift"
    swiftc -O -o "$WORK/key" "$WORK/key.swift" 2>/dev/null
  }
  "$WORK/key" "$1"
}
idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
for _ in {1..60}; do (( $(idle_seconds) >= 10 )) && break; sleep 1; done
(( $(idle_seconds) >= 10 )) || { echo "The Mac is in use; try again when it's idle."; exit 1; }

# The fixture: four real buttons. It writes their screen frames (top-left points) to $WORK/frames and moves its
# window 120 pt right on SIGUSR1.
cat > "$WORK/fixture.swift" <<'SWIFT'
import AppKit
let out = CommandLine.arguments[1]
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(
  contentRect: NSRect(x: 0, y: 0, width: 760, height: 380), styleMask: [.titled], backing: .buffered, defer: false)
window.title = "Zen sketch fixture"
let top = NSScreen.screens[0].frame.height
window.setFrameTopLeftPoint(NSPoint(x: 300, y: top - 200))
let content = NSView(frame: NSRect(x: 0, y: 0, width: 760, height: 380))
window.contentView = content
var buttons: [NSButton] = []
for (i, name) in ["Inspector", "Timeline", "Export", "Share"].enumerated() {
  let b = NSButton(title: name, target: nil, action: nil)
  b.bezelStyle = .rounded
  b.frame = NSRect(x: 50 + (i % 2) * 400, y: i < 2 ? 260 : 80, width: 160, height: 32)
  content.addSubview(b)
  buttons.append(b)
}
func report() {
  let lines = buttons.map { b -> String in
    let r = window.convertToScreen(b.convert(b.bounds, to: nil))
    return "\(Int(r.minX)) \(Int(top - r.maxY)) \(Int(r.width)) \(Int(r.height))"
  }
  try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
}
signal(SIGUSR1, SIG_IGN)
let moves = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
moves.setEventHandler {
  var frame = window.frame
  frame.origin.x += 120
  window.setFrame(frame, display: true)
  report()
}
moves.resume()
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { report() }
app.run()
SWIFT
swiftc -O -o "$WORK/ZenSketchFixture" "$WORK/fixture.swift" 2>"$WORK/fixture-build.txt" \
  || { echo "The fixture didn't build: $(head -3 "$WORK/fixture-build.txt")"; exit 1; }
"$WORK/ZenSketchFixture" "$WORK/frames" &
FIXTURE=$!
trap 'kill $FIXTURE 2>/dev/null' EXIT
for _ in {1..40}; do [[ -s "$WORK/frames" ]] && break; sleep 0.1; done
[[ -s "$WORK/frames" ]] || { echo "The fixture didn't report its buttons."; exit 1; }
sleep 0.5

# The fixture's controls as Zen lists them: the numbers of its four buttons.
LIST=$(control '{"name":"ui_elements","app":"ZenSketchFixture"}')
num() { print -r -- "$LIST" | grep -F "\"$1\"" | head -1 | sed -E 's/^\[([0-9]+)\].*/\1/'; }
INSPECTOR=$(num Inspector); TIMELINE=$(num Timeline); EXPORT=$(num Export); SHARE=$(num Share)
[[ -n "$INSPECTOR" && -n "$TIMELINE" && -n "$EXPORT" && -n "$SHARE" ]] \
  || { echo "Zen didn't list the fixture's buttons:"; print -r -- "$LIST" | head -12; exit 1; }

# The area to compare captures in: all four buttons, padded but inside the window (the wallpaper beside it moves).
read -r AX AY AW AH <<< "$(awk 'NR == 1 { x = $1; y = $2; X = $1 + $3; Y = $2 + $4 }
  { if ($1 < x) x = $1; if ($2 < y) y = $2; if ($1 + $3 > X) X = $1 + $3; if ($2 + $4 > Y) Y = $2 + $4 }
  END { print x - 40, y - 60, X - x + 80, Y - y + 120 }' "$WORK/frames")"
same_image() { [[ "$(python3 Scripts/pixel-diff.py "$1" "$2")" == 0 ]]; }

# draw
THREADS_MARK="$WORK/threads-mark"; touch "$THREADS_MARK"; sleep 1
mark
RESULT=$(control "{\"name\":\"sketch\",\"shapes\":[
  {\"shape\":\"circle\",\"target\":{\"element\":$INSPECTOR}},
  {\"shape\":\"underline\",\"target\":{\"element\":$TIMELINE}},
  {\"shape\":\"arrow\",\"from\":{\"element\":$INSPECTOR},\"to\":{\"element\":$EXPORT}},
  {\"shape\":\"number\",\"n\":1,\"target\":{\"element\":$SHARE}}]}")
sleep 2.5
SHOWN=$(canvas)
COUNT=$(print -r -- "$SHOWN" | grep -c '^sketch\.')
REVEALED=$(since | grep -c "sketch: shape [0-9]* revealed")
SCREEN=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); var f = $.NSScreen.screens.js.map(s => s.frame);
  var r = f.reduce((a, b) => ({x: Math.min(a.x, b.origin.x), w: Math.max(a.w, b.origin.x + b.size.width)}), {x: 0, w: 0}); r.x + " " + r.w')
OUTSIDE=$(print -r -- "$SHOWN" | awk -v left="${SCREEN% *}" -v right="${SCREEN#* }" '$3 < left - 1 || $3 + $5 > right + 1 { print $1 }')
if [[ "$RESULT" == OK* ]] && (( COUNT == 4 && REVEALED == 4 )) && [[ -z "$OUTSIDE" ]]; then
  ok "draw (4 shapes revealed: $(since | grep -o 'revealed [a-z(]*[a-z ]*' | sort | uniq -c | xargs))"
else bad "draw" "result: $(head -2 <<< "$RESULT" | tr '\n' ' '); $COUNT on the canvas, $REVEALED revealed${OUTSIDE:+, off screen: $OUTSIDE}"; fi
BEFORE_MOVE="$SHOWN"

# follows
kill -USR1 $FIXTURE; sleep 1.8
AFTER_MOVE=$(canvas)
MOVED=$(join <(print -r -- "$BEFORE_MOVE") <(print -r -- "$AFTER_MOVE") | awk '{ d = $6 - $2; if (d > 100 && d < 140) n++ } END { print n + 0 }')
(( MOVED == COUNT && COUNT > 0 )) && ok "follows ($MOVED of $COUNT moved with the window)" \
  || bad "follows" "$MOVED of $COUNT moved; before: $(tr '\n' ';' <<< "$BEFORE_MOVE") after: $(tr '\n' ';' <<< "$AFTER_MOVE")"

# escape and not captured: the buttons (now 120 pt right) with the sketch up, then after it ends
read -r AX AY AW AH <<< "$((AX + 120)) $AY $AW $AH"
screencapture -x -R"$AX,$AY,$AW,$AH" "$WORK/with.png"
mark; esc; sleep 1.2
LEFT=$(canvas)
if await "sketch: ended (escape)" 1 && [[ -z "$LEFT" ]]; then ok "escape (ended, canvas empty)"
else bad "escape" "$(since | grep 'sketch:' | tail -2 | tr '\n' ' ') canvas: $(tr '\n' ';' <<< "$LEFT")"; fi
screencapture -x -R"$AX,$AY,$AW,$AH" "$WORK/without.png"
same_image "$WORK/with.png" "$WORK/without.png" && ok "not captured" \
  || bad "not captured" "the capture with the sketch differs from the one without: $WORK/with.png $WORK/without.png"

# saved
SAVED=$(find "$HOME/.pixelzen/threads" -path '*/sketches/*' -type f -newer "$THREADS_MARK" 2>/dev/null | head -1)
if [[ -n "$SAVED" ]]; then ok "saved (${SAVED#$HOME/.pixelzen/})"
elif since | grep -q "couldn't save replay"; then bad "saved" "$(since | grep "couldn't save replay" | tail -1)"
else skip "saved" "no thread was open, so nothing to save into"; fi

# refusals
mark
BAD_ELEMENT=$(control '{"name":"sketch","shapes":[{"shape":"circle","target":{"element":999}}]}')
NINE=$(python3 -c "import json; print(json.dumps({'name': 'sketch', 'shapes': [{'shape': 'box', 'target': {'element': $INSPECTOR}}] * 9}))")
TOO_MANY=$(control "$NINE")
sleep 0.8
if [[ "$BAD_ELEMENT" == ERROR* && "$TOO_MANY" == ERROR* ]] && [[ -z "$(canvas)" ]] && ! since | grep -q "sketch: shape"; then
  ok "refusals (unknown element and nine shapes)"
else bad "refusals" "999: $(head -2 <<< "$BAD_ELEMENT" | tr '\n' ' '); nine: $(head -2 <<< "$TOO_MANY" | tr '\n' ' ')"; fi

# idle after
sleep 2
C=$(cpu 5)
(( $(echo "$C < 0.5" | bc) )) && ok "idle after ($C%)" || bad "idle after" "$C% (limit 0.5%)"

# engine
if (( ENGINE )); then
  mark
  zen talk; sleep 1.2
  zen heard "\"text\": \"In the Zen sketch fixture window, circle the Inspector button and draw an arrow from it to Export, and tell me what each is for.\""
  if await "sketch: shape" 40; then
    sleep 12
    ok "engine ($(since | grep -o 'sketch: shape [0-9]* revealed.*' | tr '\n' ';'))"
  else bad "engine" "no sketch in 40 s: $(since | grep -E 'brain: (task|steps)|sketch' | tail -3 | tr '\n' ' ')"; fi
  esc; sleep 1
fi

(( FAILS == 0 )) && echo "All sketch checks passed." || { echo "$FAILS failed."; exit 1; }
