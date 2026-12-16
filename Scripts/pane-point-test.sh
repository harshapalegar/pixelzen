#!/bin/zsh
# Pointing inside a System Settings pane, as on 2026-12-07: Zen pointed at the Default web browser pop-up in
# Desktop & Dock by a screenshot coordinate, and the ring never appeared (the control, found by a hit test, gave no
# AX window, so the ring waited for one forever). Each row prints OK or what went wrong:
#
#   by coordinate  point_at the pop-up's centre in screenshot pixels: `guide: ring shown` within 2 s, and the ring's
#                  frame holds the pop-up's centre
#   by element     the same pop-up by its number from ui_elements: shown the same way
#   sketch         a circle around it by coordinate: `sketch: shape 0 revealed` and a sketch frame around it
#   no waiting     no `guide: ring waiting for its window` line
#
# Needs a local build (./build.sh) running with dev hooks on, Accessibility for it and for the Terminal (to find the
# pop-up's frame), and Screen Recording for it. Opens System Settings and quits it at the end. Takes about 30 s.
# Usage: Scripts/pane-point-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
WORK="$(mktemp -d -t zen-pane-point)"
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
control() {
  local out; out=$(mktemp "$WORK/control-XXXXXX"); rm -f "$out"
  osascript -l JavaScript "$POST" com.pixelzen.app.action \
    "$(python3 -c 'import json,sys; print(json.dumps({"action": "control", "json": sys.argv[1], "out": sys.argv[2]}))' "$1" "$out")" >/dev/null
  for _ in {1..100}; do [[ -s "$out" ]] && break; sleep 0.1; done
  cat "$out" 2>/dev/null
}
ring_frame() {
  rm -f "$WORK/ring"; zen ringFrame "\"out\": \"$WORK/ring\""
  for _ in {1..30}; do [[ -s "$WORK/ring" ]] && break; sleep 0.1; done; cat "$WORK/ring" 2>/dev/null
}
contains() {  # contains "x y w h" X Y
  local x y w h; read -r x y w h <<< "$1"
  [[ "$1" != none && -n "$h" ]] && (( $2 >= x && $2 <= x + w && $3 >= y && $3 <= y + h ))
}

# The pop-up's screen frame (top-left points), scrolled into view, from the Terminal's own Accessibility.
cat > "$WORK/find.swift" <<'SWIFT'
import AppKit
import ApplicationServices
guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first
else { exit(1) }
let root = AXUIElementCreateApplication(app.processIdentifier)
func attr<T>(_ e: AXUIElement, _ a: String) -> T? {
  var v: CFTypeRef?
  return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v as? T : nil
}
func text(_ e: AXUIElement) -> String {
  [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute].compactMap { attr(e, $0) as String? }
    .joined(separator: " ").lowercased()
}
var found: AXUIElement?
var previousText = ""
func walk(_ e: AXUIElement, _ depth: Int) {
  guard found == nil, depth < 30 else { return }
  let role: String = attr(e, kAXRoleAttribute) ?? ""
  if role == "AXStaticText" { previousText = text(e) }
  if role == "AXPopUpButton", text(e).contains("browser") || previousText.contains("default web browser") {
    found = e
    return
  }
  for child in (attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { walk(child, depth + 1) }
}
for window in (attr(root, kAXWindowsAttribute) as [AXUIElement]?) ?? [] { walk(window, 0) }
guard let popUp = found else { exit(2) }
func frame(_ e: AXUIElement) -> CGRect {
  var position = CGPoint.zero
  var size = CGSize.zero
  if let v: AXValue = attr(e, kAXPositionAttribute) { AXValueGetValue(v, .cgPoint, &position) }
  if let v: AXValue = attr(e, kAXSizeAttribute) { AXValueGetValue(v, .cgSize, &size) }
  return CGRect(origin: position, size: size)
}
// It's near the bottom of Desktop & Dock, out of view. Neither AXScrollToVisible nor the scroll wheel scrolls the pane
// from here; its scroll bar's value does: find the value that puts the pop-up in the middle of the pane.
var scrollArea: AXUIElement?
var ancestor: AXUIElement? = attr(popUp, kAXParentAttribute)
while let current = ancestor {
  if (attr(current, kAXRoleAttribute) as String?) == "AXScrollArea" { scrollArea = current; break }
  ancestor = attr(current, kAXParentAttribute)
}
if let scrollArea, let bar: AXUIElement = attr(scrollArea, kAXVerticalScrollBarAttribute) {
  let target = frame(scrollArea).midY
  var low = 0.0
  var high = 1.0
  for _ in 0..<12 {
    let value = (low + high) / 2
    AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, value as CFNumber)
    usleep(150_000)
    let y = frame(popUp).midY
    if abs(y - target) < 20 { break }
    if y > target { low = value } else { high = value }
  }
}
usleep(400_000)
let shown = frame(popUp)
print(Int(shown.minX), Int(shown.minY), Int(shown.width), Int(shown.height), (attr(popUp, kAXValueAttribute) as String?) ?? "")
SWIFT
swiftc -O -o "$WORK/find" "$WORK/find.swift" 2>"$WORK/find-build.txt" || { echo "The finder didn't build: $(head -3 "$WORK/find-build.txt")"; exit 1; }

PANE=$(control '{"name":"open_settings_pane","pane":"Desktop & Dock"}')
[[ "$PANE" == OK* ]] || { echo "Couldn't open Desktop & Dock: $(head -2 <<< "$PANE")"; exit 1; }
trap 'osascript -e "tell application \"System Settings\" to quit" >/dev/null 2>&1' EXIT
sleep 1.5
POPUP=$("$WORK/find") || { echo "No Default web browser pop-up found in Desktop & Dock."; exit 1; }
read -r PX PY PW PH BROWSER <<< "$POPUP"
CX=$((PX + PW / 2)); CY=$((PY + PH / 2))
echo "pop-up at $POPUP (centre $CX,$CY)"
SH=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSScreen.mainScreen.frame.size.height')
(( CY > 0 && CY < ${SH%.*} - 20 )) || { echo "The pop-up didn't scroll into view (screen height $SH)."; exit 1; }

# by coordinate: a screenshot first (it sets the mapping), then the centre in its pixels.
SHOT=$(control '{"name":"screenshot"}')
IW=$(sed -nE 's/.*, ([0-9]+)x[0-9]+ pixels.*/\1/p' <<< "$SHOT" | head -1)
DW=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSScreen.mainScreen.frame.size.width')
[[ -n "$IW" && -n "$DW" ]] || { echo "No screenshot: $(head -2 <<< "$SHOT")"; exit 1; }
IX=$(echo "$CX * $IW / $DW" | bc); IY=$(echo "$CY * $IW / $DW" | bc)
mark
R=$(control "{\"name\":\"point_at\",\"coordinate\":[$IX,$IY],\"caption\":\"Default web browser\"}")
if await "guide: ring shown" 2 && contains "$(ring_frame)" $CX $CY; then ok "by coordinate ($(since | grep -o 'guide: point .*' | head -1))"
else bad "by coordinate" "$(head -2 <<< "$R" | tr '\n' ' '); $(since | grep -E 'guide:' | tail -3 | tr '\n' ' ') ring: $(ring_frame)"; fi
WAITED=$(since | grep -F "ring waiting for its window")
zen escape; sleep 1

# by element
# (A long pane's list stops before its last controls: filter it by the pop-up's value.)
LIST=$(control "$(python3 -c 'import json, sys; print(json.dumps({"name": "ui_elements", "app": "System Settings", "text": sys.argv[1]}))' "$BROWSER")")
N=$(grep -iE 'pop-up|menu button' <<< "$LIST" | head -1 | sed -E 's/^\[([0-9]+)\].*/\1/')
if [[ -n "$N" ]]; then
  mark
  R=$(control "{\"name\":\"point_at\",\"element\":$N,\"caption\":\"Default web browser\"}")
  if await "guide: ring shown" 2 && contains "$(ring_frame)" $CX $CY; then ok "by element ($N)"
  else bad "by element" "$(head -1 <<< "$R"); $(since | grep -E 'guide:' | tail -3 | tr '\n' ' ')"; fi
  WAITED+=$(since | grep -F "ring waiting for its window")
  zen escape; sleep 1
else bad "by element" "not in the list for \"$BROWSER\": $(head -4 <<< "$LIST" | tr '\n' ' ')"; fi

# sketch by coordinate
SHOT=$(control '{"name":"screenshot"}')
mark
R=$(control "{\"name\":\"sketch\",\"shapes\":[{\"shape\":\"circle\",\"target\":{\"coordinate\":[$IX,$IY]}}]}")
sleep 1.5
rm -f "$WORK/canvas"; zen canvasFrames "\"out\": \"$WORK/canvas\""
for _ in {1..30}; do [[ -s "$WORK/canvas" ]] && break; sleep 0.1; done
AROUND=$(python3 - "$WORK/canvas" $CX $CY <<'PY'
import json, sys
shown = json.load(open(sys.argv[1])) if open(sys.argv[1]).read().strip() else {}
x, y = int(sys.argv[2]), int(sys.argv[3])
print(sum(1 for k, r in shown.items() if k.startswith("sketch.") and r["x"] <= x <= r["x"] + r["width"] and r["y"] <= y <= r["y"] + r["height"]))
PY
)
if since | grep -q "sketch: shape 0 revealed" && (( ${AROUND:-0} >= 1 )); then ok "sketch (a circle around the pop-up)"
else bad "sketch" "$(head -2 <<< "$R" | tr '\n' ' '); $(since | grep -E 'sketch:' | tail -2 | tr '\n' ' ') around: ${AROUND:-0}"; fi
WAITED+=$(since | grep -F "ring waiting for its window")
zen escape; sleep 1

[[ -z "$WAITED" ]] && ok "no waiting" || bad "no waiting" "$(head -1 <<< "$WAITED" | cut -c 27-)"
(( FAILS == 0 )) && echo "All pane pointing checks passed." || { echo "$FAILS failed."; exit 1; }
