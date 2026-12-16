#!/bin/zsh
# A ring on something with no accessibility (SHOW-ME-PLAN §1.2.1 P), in the running PixelZen. The fixture is a small
# window drawing a textured picture with no controls in it (as a Figma canvas, a photo or a video is to Zen); the
# script moves the picture inside it as panning would. Each row prints OK or what went wrong:
#
#   point          point_at with a coordinate in the picture: `guide: point coordinate …` and
#                  `patch: following window <id> at 4 fps`
#   pans           the picture moves 60 pt right and 40 pt up: the ring follows (within 6 pt)
#   window moves   the window moves 150 pt: the ring moves with it (within 6 pt)
#   cpu            while the ring follows: PixelZen under 3%
#   plain spot     a ring on a plain grey area stays where it is (`patch: nothing distinct`), it doesn't end
#   lost           the picture is replaced by a different one: `patch: lost`, then `guide: ring ended (moved)`
#   idle after     2 s after: under 0.5%
#
# Needs a local build (./build.sh) running with dev hooks on, Screen Recording and Accessibility granted to it, and jq.
# Waits for an idle Mac. Takes about a minute.
# Usage: Scripts/patch-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
PID=$(pgrep -x PixelZen | head -1)
[[ -n "$PID" ]] || { echo "PixelZen isn't running"; exit 1; }
command -v jq >/dev/null || { echo "Needs jq (brew install jq)"; exit 1; }
WORK="$(mktemp -d -t zen-patch)"
POST="$WORK/post.js"
cat > "$POST" <<'JS'
function run(argv) {
  ObjC.import("Foundation")
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    argv[0], $(), $(JSON.parse(argv[1])), true)
}
JS
zen() { osascript -l JavaScript "$POST" com.pixelzen.app.action "{\"action\": \"$1\"${2:+, $2}}" >/dev/null; }
control() { Scripts/control-test.sh "$1" "$WORK/result.txt" 2>&1; }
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
ring_frame() {
  rm -f "$WORK/frame"; zen ringFrame "\"out\": \"$WORK/frame\""
  for _ in {1..30}; do [[ -s "$WORK/frame" ]] && break; sleep 0.1; done; cat "$WORK/frame" 2>/dev/null
}
cpu() {
  local total=0 n=0 v
  for _ in $(seq "$1"); do v=$(ps -o %cpu= -p "$PID" | tr -d ' '); total=$(echo "$total + ${v:-0}" | bc); n=$((n + 1)); sleep 1; done
  echo "scale=2; $total / $n" | bc
}
abs() { echo "${1#-}"; }
idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
for _ in {1..60}; do (( $(idle_seconds) >= 10 )) && break; sleep 1; done
(( $(idle_seconds) >= 10 )) || { echo "The Mac is in use; try again when it's idle."; exit 1; }

# The fixture: a window at (300, 200), 700×500, drawing a seeded texture offset by "dx dy seed" from $WORK/state
# (read every 50 ms). Its view is no accessibility element, so Zen finds only the window under a point.
cat > "$WORK/fixture.swift" <<'SWIFT'
import AppKit
let statePath = CommandLine.arguments[1]
final class Canvas: NSView {
  var dx = 0.0, dy = 0.0, seed: UInt64 = 1
  override var isFlipped: Bool { true }
  override func isAccessibilityElement() -> Bool { false }
  override func draw(_ dirty: NSRect) {
    NSColor(white: 0.55, alpha: 1).setFill(); bounds.fill()
    var rng = seed
    func next() -> Double { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return Double(rng >> 33) / Double(1 << 31) }
    // A plain grey strip on the right (x ≥ 560) for the "plain spot" row; texture elsewhere.
    for _ in 0..<1400 {
      let x = next() * 1400 - 350 + dx, y = next() * 1100 - 300 + dy
      if x > 520 { continue }
      NSColor(hue: next(), saturation: 0.7, brightness: 0.3 + next() * 0.7, alpha: 1).setFill()
      NSRect(x: x, y: y, width: 6 + next() * 40, height: 6 + next() * 40).fill()
    }
    NSColor(white: 0.55, alpha: 1).setFill(); NSRect(x: 540, y: 0, width: bounds.width - 540, height: bounds.height).fill()
  }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 300, y: 200, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
window.title = "Zen patch fixture"
let canvas = Canvas(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
window.contentView = canvas
let top = NSScreen.screens[0].frame.height
window.setFrameTopLeftPoint(NSPoint(x: 300, y: top - 200))
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
  guard let text = try? String(contentsOfFile: statePath, encoding: .utf8) else { return }
  let parts = text.split(separator: " ").compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
  guard parts.count >= 3 else { return }
  if parts.count >= 5 { window.setFrameTopLeftPoint(NSPoint(x: parts[3], y: top - parts[4])) }
  if canvas.dx != parts[0] || canvas.dy != parts[1] || canvas.seed != UInt64(parts[2]) {
    canvas.dx = parts[0]; canvas.dy = parts[1]; canvas.seed = UInt64(parts[2]); canvas.needsDisplay = true
  }
}
app.run()
SWIFT
swiftc -O -o "$WORK/fixture" "$WORK/fixture.swift" 2>"$WORK/fixture-build.txt" || { echo "The fixture didn't build: $(head -3 "$WORK/fixture-build.txt")"; exit 1; }
print "0 0 1 300 200" > "$WORK/state"
"$WORK/fixture" "$WORK/state" &
FIXTURE=$!
trap 'kill $FIXTURE 2>/dev/null' EXIT
sleep 2.5

# A point in the picture, in screenshot pixels: the screenshot maps points to pixels by its scale.
SHOT=$(control '{"name":"screenshot"}')
SCALE=$(printf '%s\n' "$SHOT" | sed -n 's/.*Screenshot of [^,]*, \([0-9]*\)x[0-9]* pixels.*/\1/p')
WIDTH=$(swift -e 'import AppKit
print(Int(NSScreen.screens[0].frame.width))' 2>/dev/null)
S=$(echo "scale=4; ${SCALE:-0} / ${WIDTH:-1}" | bc)
px() { echo "scale=0; $1 * $S / 1" | bc; }
# The picture's point (300 + 250, 200 + 28 title bar + 220) = (550, 448).
mark
R=$(control "$(jq -nc --argjson x "$(px 550)" --argjson y "$(px 448)" '{name:"point_at",coordinate:[$x,$y],caption:"This patch"}')")
if await "guide: point coordinate" 3 && await "patch: following window" 4; then ok "point ($(since | grep -F 'patch: following' | tail -1 | cut -c 27-))"
else bad "point" "answer: ${R:0:160}; log: $(since | grep -E 'guide:|patch:' | tail -2)"; fi
sleep 1
read -r AX AY _ _ <<< "$(ring_frame)"

# pans
print "60 -40 1 300 200" > "$WORK/state"; sleep 2
read -r BX BY _ _ <<< "$(ring_frame)"
if [[ "${AX:-}" == <-> && "${BX:-}" == <-> ]] && (( $(abs $(( BX - AX - 60 ))) <= 6 && $(abs $(( BY - AY + 40 ))) <= 6 )); then
  ok "pans ($AX,$AY → $BX,$BY)"
else bad "pans" "ring at ${AX:-?},${AY:-?} then ${BX:-?},${BY:-?} (wanted +60, -40)"; fi

# window moves
print "60 -40 1 450 200" > "$WORK/state"; sleep 2
read -r CX CY _ _ <<< "$(ring_frame)"
if [[ "${BX:-}" == <-> && "${CX:-}" == <-> ]] && (( $(abs $(( CX - BX - 150 ))) <= 6 && $(abs $(( CY - BY ))) <= 6 )); then
  ok "window moves ($BX,$BY → $CX,$CY)"
else bad "window moves" "ring at ${BX:-?},${BY:-?} then ${CX:-?},${CY:-?} (wanted +150, 0)"; fi

C=$(cpu 15)
(( $(echo "$C < 3" | bc) )) && ok "cpu while following ($C%)" || bad "cpu while following" "$C% (limit 3%)"

# lost: a different picture in the same place
mark
print "60 -40 7 450 200" > "$WORK/state"
if await "patch: lost" 4 && await "guide: ring ended (moved)" 3; then ok "lost ($(since | grep -F 'patch: lost' | tail -1 | cut -c 27-))"
else bad "lost" "$(since | grep -E 'guide:|patch:' | tail -2)"; fi
sleep 2.5

# plain spot: the grey strip at the picture's right, x = 450 + 620
print "0 0 1 450 200" > "$WORK/state"; sleep 1
control '{"name":"screenshot"}' >/dev/null
mark
control "$(jq -nc --argjson x "$(px 1070)" --argjson y "$(px 448)" '{name:"point_at",coordinate:[$x,$y],caption:"Plain"}')" >/dev/null
await "patch: nothing distinct" 4
sleep 2
if since | grep -qF "patch: nothing distinct" && ! since | grep -qF "ring ended" && [[ "$(ring_frame)" != none ]]; then ok "plain spot (ring stays)"
else bad "plain spot" "ring $(ring_frame); $(since | grep -E 'guide:|patch:' | tail -2)"; fi
zen escape; sleep 1

kill $FIXTURE 2>/dev/null; sleep 8  # the ring, the flight home and the capture are done
C=$(cpu 5)
(( $(echo "$C < 0.5" | bc) )) && ok "idle after ($C%)" || bad "idle after" "$C% (limit 0.5%)"

(( FAILS == 0 )) && echo "All patch checks passed." || { echo "$FAILS failed."; exit 1; }
