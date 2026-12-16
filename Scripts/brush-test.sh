#!/bin/zsh
# The ⌥⌃ brush (SKETCH-PLAN §2), in the running PixelZen, with synthetic keys and pointer paths over a fixture window
# of real buttons. Each row prints OK or what went wrong:
#
#   shortcut       ⌃⌥ pressed and let go within 0.1 s: no `brush: started` (⌃⌥ shortcuts never flash it)
#   key cancels    ⌃⌥ then → within 0.1 s: no `brush: started`
#   reveal         ⌃⌥ held 1 s: `brush: started`, then `brush: ended` on release; nothing was heard (no listen)
#   shared         while brushing, a screen capture of the pointer's area differs from one after it fades: the
#                  stroke is visible to Zoom, Meet, QuickTime and ⇧⌘5
#   loop           a loop around the fixture's "Target" button: `brush: snapped ring around a button`
#   underline      a slow stroke just under the "Underline me" button: `brush: snapped underline`
#   flick          a fast straight stroke ending on the "Flick to me" button: `brush: snapped arrow`
#   locked         a double tap locks it (`brush: locked`); typing doesn't end it; Esc does (`brush: ended`)
#   cpu            while brushing with the pointer moving: PixelZen under 8%
#   idle after     3 s after: nothing on the canvas (`canvasFrames` is empty) and PixelZen under 0.5%
#
# Needs a local build (./build.sh) running with dev hooks on, Accessibility for it, Screen Recording for the Terminal
# (screencapture), the talk key on ⌥ with Hold to talk, double-tap lock and "Brush with ⌥⌃" on. Presses keys and moves the pointer:
# waits for an idle Mac. Takes about a minute.
# Usage: Scripts/brush-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
PID=$(pgrep -x PixelZen | head -1)
[[ -n "$PID" ]] || { echo "PixelZen isn't running"; exit 1; }
WORK="$(mktemp -d -t zen-brush)"
swift_e() {
  local code="$1" file="$WORK/run-$RANDOM.swift"; shift; [[ "${1:-}" == -- ]] && shift
  printf '%s\n' "$code" > "$file" && swift "$file" "$@"
}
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
cpu() {
  local total=0 n=0 v
  for _ in $(seq "$1"); do v=$(ps -o %cpu= -p "$PID" | tr -d ' '); total=$(echo "$total + ${v:-0}" | bc); n=$((n + 1)); sleep 1; done
  echo "scale=2; $total / $n" | bc
}
canvas() {
  rm -f "$WORK/canvas"; zen canvasFrames "\"out\": \"$WORK/canvas\""
  for _ in {1..30}; do [[ -s "$WORK/canvas" ]] && break; sleep 0.1; done; cat "$WORK/canvas" 2>/dev/null
}
idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
for _ in {1..60}; do (( $(idle_seconds) >= 10 )) && break; sleep 1; done
(( $(idle_seconds) >= 10 )) || { echo "The Mac is in use; try again when it's idle."; exit 1; }

# The brush's keys and pointer, as the HID sends them: ⌃ (59, device bit 0x01) then ⌥ (58, 0x20).
#   brush HOLD [MODE] [X Y R]: hold the chord HOLD s while the pointer does MODE:
#     still | loop (a circle of radius R around X,Y, then rests) | under (slowly from X-R to X+R at Y, then rests)
#     | flick (fast from X-260,Y+160 to X,Y, then rests) | sweep (back and forth, for CPU) | arrow (presses → at 0.05 s)
#     | lock (two quick taps, then holds nothing) | type (while locked: types "a", then Esc)
cat > "$WORK/brush.swift" <<'SWIFT'
import CoreGraphics
import Foundation
let src = CGEventSource(stateID: .hidSystemState)
let ctl = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x01)
let both = CGEventFlags(rawValue: ctl.rawValue | CGEventFlags.maskAlternate.rawValue | 0x20)
func key(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
  let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
  e?.flags = flags
  e?.post(tap: .cghidEventTap)
}
func move(_ p: CGPoint) {
  CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}
func press() { key(59, true, ctl); usleep(20_000); key(58, true, both) }
func release() { key(58, false, ctl); usleep(20_000); key(59, false, []) }
let a = CommandLine.arguments
let hold = Double(a[1]) ?? 1
let mode = a.count > 2 ? a[2] : "still"
let x = a.count > 3 ? Double(a[3])! : 600, y = a.count > 4 ? Double(a[4])! : 400, r = a.count > 5 ? Double(a[5])! : 60
let tick: Double = 1.0 / 120
func path(_ seconds: Double, _ at: (Double) -> CGPoint) {
  let steps = max(1, Int(seconds / tick))
  for i in 0...steps { move(at(Double(i) / Double(steps))); usleep(UInt32(tick * 1_000_000)) }
}
switch mode {
case "lock":
  press(); usleep(60_000); release(); usleep(80_000); press(); usleep(60_000); release()
  exit(0)
case "type":
  key(0, true, []); key(0, false, []); usleep(400_000)
  key(53, true, []); key(53, false, [])
  exit(0)
default: break
}
move(CGPoint(x: x, y: y)); usleep(100_000)
press()
let started = Date()
switch mode {
case "arrow":
  usleep(50_000); key(124, true, both); key(124, false, both)
case "loop":
  usleep(300_000)
  path(0.9) { t in let angle = -0.6 + t * 2.15 * .pi; return CGPoint(x: x + r * cos(angle), y: y + r * 0.7 * sin(angle)) }
case "under":
  usleep(300_000)
  path(0.7) { t in CGPoint(x: x - r + 2 * r * t, y: y) }
case "flick":
  move(CGPoint(x: x - 260, y: y + 160)); usleep(300_000)
  path(0.18) { t in CGPoint(x: x - 260 + 260 * t, y: y + 160 - 160 * t) }
case "sweep":
  usleep(200_000)
  path(hold - 0.4) { t in CGPoint(x: x + 200 * sin(t * 18), y: y + 80 * sin(t * 7)) }
default: break
}
let left = hold - Date().timeIntervalSince(started)
if left > 0 { usleep(UInt32(left * 1_000_000)) }
release()
SWIFT
swiftc -O -o "$WORK/brush" "$WORK/brush.swift" 2>"$WORK/brush-build.txt" || { echo "The key helper didn't build: $(head -3 "$WORK/brush-build.txt")"; exit 1; }
brush() { "$WORK/brush" "$@" 2>/dev/null; }

# The fixture: three real buttons whose screen frames (top-left points) it writes to $WORK/frames.
cat > "$WORK/fixture.swift" <<'SWIFT'
import AppKit
let out = CommandLine.arguments[1]
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
window.title = "Zen brush fixture"
let top = NSScreen.screens[0].frame.height
window.setFrameTopLeftPoint(NSPoint(x: 360, y: top - 180))
let content = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
window.contentView = content
let names = ["Target", "Underline me", "Flick to me"]
var buttons: [NSButton] = []
for (i, name) in names.enumerated() {
  let b = NSButton(title: name, target: nil, action: nil)
  b.bezelStyle = .rounded
  b.frame = NSRect(x: 60 + i * 190, y: 200, width: 150, height: 32)
  content.addSubview(b)
  buttons.append(b)
}
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
  let lines = buttons.map { b -> String in
    let r = window.convertToScreen(b.convert(b.bounds, to: nil))
    return "\(Int(r.minX)) \(Int(top - r.maxY)) \(Int(r.width)) \(Int(r.height))"
  }
  try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
}
app.run()
SWIFT
swiftc -O -o "$WORK/fixture" "$WORK/fixture.swift" 2>"$WORK/fixture-build.txt" || { echo "The fixture didn't build: $(head -3 "$WORK/fixture-build.txt")"; exit 1; }
"$WORK/fixture" "$WORK/frames" &
FIXTURE=$!
trap 'kill $FIXTURE 2>/dev/null' EXIT
for _ in {1..40}; do [[ -s "$WORK/frames" ]] && break; sleep 0.1; done
read -r TX TY TW TH <<< "$(sed -n 1p "$WORK/frames")"
read -r UX UY UW UH <<< "$(sed -n 2p "$WORK/frames")"
read -r FX FY FW FH <<< "$(sed -n 3p "$WORK/frames")"
[[ -n "${TX:-}" ]] || { echo "The fixture didn't report its buttons."; exit 1; }
sleep 0.5

# shortcut
mark; brush 0.1; sleep 0.8
since | grep -q "brush: started" && bad "shortcut" "a 0.1 s ⌃⌥ showed the brush" || ok "shortcut (no brush)"

# key cancels
mark; brush 0.4 arrow; sleep 0.8
since | grep -q "brush: started" && bad "key cancels" "⌃⌥→ showed the brush" || ok "key cancels (no brush)"

# reveal
mark; brush 1.0; sleep 0.5
if await "brush: started" 1 && await "brush: ended" 1 && ! since | grep -q "state: listening"; then ok "reveal (started, ended, nothing heard)"
else bad "reveal" "$(since | grep -E 'brush:|heard|state:' | tail -3)"; fi
sleep 1

# shared: capture the pointer's area mid-stroke and after
CX=900; CY=600
brush 1.6 sweep $CX $CY &
KEYS=$!
sleep 0.9
screencapture -x -R"$((CX - 220)),$((CY - 100)),440,200" "$WORK/during.png"
wait $KEYS; sleep 1.5
screencapture -x -R"$((CX - 220)),$((CY - 100)),440,200" "$WORK/after.png"
DIFFERENT=$(python3 Scripts/pixel-diff.py "$WORK/during.png" "$WORK/after.png")
if (( ${DIFFERENT:-0} > 200 )); then
  ok "shared (the stroke shows in a screen capture: $DIFFERENT pixels)"
else bad "shared" "the capture mid-stroke equals the one after: $WORK/during.png"; fi

# loop around "Target"
mark; brush 2.0 loop $((TX + TW / 2)) $((TY + TH / 2)) $((TW / 2 + 30)); sleep 0.5
await "brush: snapped ring around" 2 && ok "loop ($(since | grep -F 'brush: snapped' | tail -1 | cut -c 27-))" \
  || bad "loop" "$(since | grep -E 'brush:' | tail -3)"
sleep 2.5

# underline under "Underline me"
mark; brush 1.6 under $((UX + UW / 2)) $((UY + UH + 6)) $((UW / 2)); sleep 0.5
await "brush: snapped underline" 2 && ok "underline" || bad "underline" "$(since | grep -E 'brush:' | tail -3)"
sleep 2.5

# flick to "Flick to me"
mark; brush 1.4 flick $((FX + FW / 2)) $((FY + FH / 2)); sleep 0.5
await "brush: snapped arrow" 2 && ok "flick" || bad "flick" "$(since | grep -E 'brush:' | tail -3)"
sleep 2.5

# locked: double tap, type, Esc
mark; brush 0 lock; sleep 0.8
if await "brush: locked" 1; then
  brush 0 type; sleep 0.6
  if since | grep -q "brush: ended" && ! since | grep -q "brush: locked"; then bad "locked" "ended before Esc"
  elif await "brush: ended" 2 && ! since | grep -q "brush: cancelled"; then ok "locked (typing kept it, Esc ended it)"
  else bad "locked" "$(since | grep -E 'brush:' | tail -3)"; fi
else bad "locked" "no lock: $(since | grep -E 'brush:' | tail -3)"; fi
sleep 1

# cpu while brushing
brush 9 sweep 900 600 &
KEYS=$!
sleep 1.5
C=$(cpu 6)
wait $KEYS
(( $(echo "$C < 8" | bc) )) && ok "cpu brushing ($C%)" || bad "cpu brushing" "$C% (limit 8%)"

kill $FIXTURE 2>/dev/null; sleep 3
SHOWN=$(canvas)
C=$(cpu 5)
EMPTY=$(python3 -c 'import json, sys; t = sys.stdin.read().strip(); print(1 if not t or not json.loads(t) else 0)' <<< "$SHOWN")
if (( EMPTY )) && (( $(echo "$C < 0.5" | bc) )); then ok "idle after ($C%, canvas empty)"
else bad "idle after" "$C%, canvas $SHOWN"; fi

(( FAILS == 0 )) && echo "All brush checks passed." || { echo "$FAILS failed."; exit 1; }
