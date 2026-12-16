#!/bin/zsh
# The 1.2 checks for Esc, VoiceOver, Reduce Motion, captures and "Just show me" (SHOW-ME-PLAN §1.2.1 C), in the running
# PixelZen. Each row prints OK or what went wrong:
#
#   esc ring         a ring on System Settings' About row, then a real Esc key: `guide: ring ended (escape)`, no panel
#   esc walkthrough  a walkthrough's step 1 ring, then Esc: the ring ends and no walkthrough ring or card is left up
#   voiceover        the ring's caption is announced to assistive apps (an AX observer, as VoiceOver gets it), and a
#                    walkthrough step as "Step 1 of 3: …"
#   captures         the ring never shows in a full-screen capture (what ⇧⌘3, ⇧⌘5 and screen sharing use), a window
#                    capture of the ringed window (⇧⌘4 window mode, a shared window), or one taken in Mission Control:
#                    the ring's area matches the same capture without a ring
#   reduce motion    with Reduce Motion on, the ring shows still (`guide: ring shown (reduced motion)`) and Zen makes no
#                    timed flight; Reduce Motion is switched in Settings → Accessibility → Motion and put back
#   just show me     with "Just show me" on, asking Zen to type into TextEdit types nothing, and asking where something
#                    is still points; the setting is put back. Uses the engine in Settings (two real requests).
#
# Needs a local build (./build.sh) running with dev hooks on, Accessibility and Screen Recording granted to it, and jq.
# Waits for an idle Mac and stops if someone uses it. Takes about 3 minutes.
# Usage: Scripts/a11y-test.sh [row…]   (rows: esc voiceover captures motion readonly; default all)
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
CONFIG="$HOME/.pixelzen/config.json"
PID=$(pgrep -x PixelZen | head -1)
[[ -n "$PID" ]] || { echo "PixelZen isn't running"; exit 1; }
command -v jq >/dev/null || { echo "Needs jq (brew install jq)"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Needs a local build running with ZenDevHooks on."; exit 1; }
ROWS=("$@"); (( ${#ROWS} )) || ROWS=(esc voiceover captures motion readonly)
wants() { (( ${ROWS[(Ie)$1]} )); }
WORK="$(mktemp -d -t zen-a11y)"
# `swift -e CODE -- ARGS` reads ARGS as input files on this toolchain, so run CODE from a file instead.
swift_e() {
  local code="$1" file; file="$WORK/run-$(uuidgen).swift"; shift; [[ "${1:-}" == -- ]] && shift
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
set_config() {
  osascript -l JavaScript "$POST" com.pixelzen.app.action "$(jq -nc --arg json "$1" '{action: "setConfig", json: $json}')" >/dev/null
}
# Zen hears {text} as if said (a request, or a walkthrough command such as "stop").
hear() { osascript -l JavaScript "$POST" com.pixelzen.app.say "$(jq -nc --arg text "$1" '{text: $text, instant: true}')" >/dev/null; }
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
number_of() {  # $1 listing, $2 label: the [n] of the first line that quotes the label
  printf '%s\n' "$1" | awk -v want="\"$2\"" 'index($0, want) && /^\[[0-9]+\]/ { sub(/^\[/, ""); sub(/\].*/, ""); print; exit }'
}
esc_key() {  # a real Esc, as from the keyboard
  swift_e 'import CoreGraphics
for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap) }'
}
idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
for _ in {1..60}; do (( $(idle_seconds) >= 10 )) && break; sleep 1; done
(( $(idle_seconds) >= 10 )) || { echo "The Mac is in use; try again when it's idle."; exit 1; }

# A ring on General > About in System Settings ($1 caption, $2 extra point_at JSON). Sets N.
ring_about() {
  local list
  list=$(control '{"name":"open_settings_pane","pane":"General"}')
  N=$(number_of "$list" "About")
  mark
  control "$(jq -nc --argjson n "${N:-0}" --arg caption "$1" --argjson extra "${2:-{\}}" \
    '{name:"point_at",element:$n,$caption} + $extra')" > "$WORK/point.txt"
  await "guide: point element" 3
  sleep 1.5  # the flight lands and the ring settles
}
settings_window_id() {
  swift_e 'import CoreGraphics
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
let w = list.first { ($0[kCGWindowOwnerName as String] as? String) == "System Settings" && ($0[kCGWindowLayer as String] as? Int) == 0 }
print(w?[kCGWindowNumber as String] as? Int ?? 0)'
}
# Mean difference (0–255) between two captures inside a rect given in points ("x y w h"), both images being the same
# size; `scale` maps points to pixels.
region_diff() {
  swift_e 'import AppKit
let a = CommandLine.arguments
func image(_ path: String) -> CGImage? {
  guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
  return CGImageSourceCreateImageAtIndex(source, 0, nil)
}
guard let one = image(a[1]), let two = image(a[2]), one.width == two.width, one.height == two.height,
  let x = Double(a[3]), let y = Double(a[4]), let w = Double(a[5]), let h = Double(a[6]), let s = Double(a[7]) else { print("999"); exit(0) }
func pixels(_ image: CGImage) -> [UInt8] {
  var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
  let context = CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  return data
}
let p = pixels(one), q = pixels(two)
let x0 = max(0, Int(x * s)), y0 = max(0, Int(y * s)), x1 = min(one.width, Int((x + w) * s)), y1 = min(one.height, Int((y + h) * s))
var total = 0, n = 0
for row in stride(from: y0, to: y1, by: 1) { for col in stride(from: x0, to: x1, by: 1) {
  let i = (row * one.width + col) * 4
  for c in 0..<3 { total += abs(Int(p[i + c]) - Int(q[i + c])) }; n += 3 } }
print(n == 0 ? "999" : String(format: "%.2f", Double(total) / Double(n)))' -- "$@"
}
SCALE=$(swift_e 'import AppKit
print(Int(NSScreen.screens.first?.backingScaleFactor ?? 2))')

# ---- esc
if wants esc; then
  ring_about "Esc test"
  if [[ "$(ring_frame)" == none ]]; then bad "esc ring" "no ring came up: $(head -c 160 "$WORK/point.txt")"
  else
    mark; esc_key
    if await "guide: ring ended (escape)" 3 && [[ "$(ring_frame)" == none ]]; then ok "esc ring"
    else bad "esc ring" "$(since | grep -E 'guide:|esc' | tail -2)"; fi
  fi
  ID=$(uuidgen)
  control "$(jq -nc --arg id "$ID" '{name:"guide_steps",walkthroughID:$id,steps:[
    {caption:"About",say:"Open About."},{caption:"Software Update",say:"Then Software Update."},{caption:"Storage",say:"Then Storage."}]}')" > "$WORK/plan.txt"
  ring_about "About" "$(jq -nc --arg id "$ID" '{step:{index:1,total:3},walkthroughID:$id}')"
  if [[ "$(ring_frame)" == none ]]; then bad "esc walkthrough" "no step ring: $(head -c 160 "$WORK/plan.txt")"
  else
    mark; esc_key; sleep 1.5
    LEFT=$(since | grep -E "guide: (ring ended|walkthrough)" | tr '\n' ';')
    if [[ "$(ring_frame)" == none && "$LEFT" == *"ring ended (escape)"* ]]; then ok "esc walkthrough ($LEFT)"
    else bad "esc walkthrough" "ring $(ring_frame); log: $LEFT"; fi
  fi
  hear stop; sleep 2
  zen escape; sleep 1
fi

# ---- voiceover: watch PixelZen's announcements the way VoiceOver does
if wants voiceover; then
  cat > "$WORK/listen.swift" <<'SWIFT'
import ApplicationServices
import Foundation
let pid = pid_t(CommandLine.arguments[1])!
let app = AXUIElementCreateApplication(pid)
var observer: AXObserver?
AXObserverCreateWithInfoCallback(pid, { _, _, _, info, _ in
  let dict = info as? [String: Any]
  print((dict?[kAXAnnouncementKey as String] as? String) ?? "?"); fflush(stdout)
}, &observer)
guard let observer else { exit(1) }
AXObserverAddNotification(observer, app, kAXAnnouncementRequestedNotification as CFString, nil)
CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
CFRunLoopRunInMode(.defaultMode, Double(CommandLine.arguments[2])!, false)
SWIFT
  if ! swiftc -O -o "$WORK/listen" "$WORK/listen.swift" 2>"$WORK/listen-build.txt"; then
    bad "voiceover" "the listener didn't build: $(head -2 "$WORK/listen-build.txt")"
  fi
  "$WORK/listen" "$PID" 12 > "$WORK/heard.txt" &
  LISTENER=$!
  sleep 2
  ring_about "Click About to see this Mac's details"
  ID=$(uuidgen)
  control "$(jq -nc --arg id "$ID" '{name:"guide_steps",walkthroughID:$id,steps:[
    {caption:"About",say:"Open About."},{caption:"Software Update",say:"Then Software Update."},{caption:"Storage",say:"Then Storage."}]}')" >/dev/null
  ring_about "Open About" "$(jq -nc --arg id "$ID" '{step:{index:1,total:3},walkthroughID:$id}')"
  wait $LISTENER
  HEARD=$(tr '\n' '|' < "$WORK/heard.txt")
  if [[ "$HEARD" == *"Click About to see this Mac"* && "$HEARD" == *"Step 1 of 3"* ]]; then ok "voiceover ($HEARD)"
  else bad "voiceover" "announced: ${HEARD:-nothing}"; fi
  hear stop; sleep 2
  zen escape; sleep 1
fi

# ---- captures
if wants captures; then
  ring_about "Capture test"
  read -r RX RY RW RH <<< "$(ring_frame)"
  WID=$(settings_window_id)
  if [[ "${RX:-none}" == none ]]; then bad "captures" "no ring came up"
  else
    screencapture -x "$WORK/full-ring.png"
    screencapture -x -o -l "$WID" "$WORK/window-ring.png"
    open -a "Mission Control"; sleep 2
    screencapture -x "$WORK/mc-ring.png"
    open -a "Mission Control"; sleep 1.5
    zen escape; sleep 1.5
    screencapture -x "$WORK/full-none.png"
    screencapture -x -o -l "$WID" "$WORK/window-none.png"
    open -a "Mission Control"; sleep 2
    screencapture -x "$WORK/mc-none.png"
    open -a "Mission Control"; sleep 1.5
    FULL=$(region_diff "$WORK/full-ring.png" "$WORK/full-none.png" "$RX" "$RY" "$RW" "$RH" "$SCALE")
    # The window capture: the ring's area relative to the window, whose origin is its frame's.
    read -r WX WY <<< "$(swift_e 'import CoreGraphics
let id = Int(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]] ?? []
let b = list.first?[kCGWindowBounds as String] as? [String: Double] ?? [:]
print(Int(b["X"] ?? 0), Int(b["Y"] ?? 0))' -- "$WID")"
    WIN=$(region_diff "$WORK/window-ring.png" "$WORK/window-none.png" $((RX - WX)) $((RY - WY)) "$RW" "$RH" "$SCALE")
    MC=$(region_diff "$WORK/mc-ring.png" "$WORK/mc-none.png" 0 0 100000 100000 "$SCALE")
    # A ring's own pixels would differ by tens of levels over its outline; screens differ by a fraction otherwise.
    if (( $(echo "$FULL < 3 && $WIN < 3 && $MC < 6" | bc) )); then ok "captures (ring area differs by $FULL full, $WIN window, $MC Mission Control)"
    else bad "captures" "differences full $FULL, window $WIN, Mission Control $MC (pictures in $WORK)"; fi
  fi
  osascript -e 'tell application "System Settings" to quit' >/dev/null 2>&1; sleep 1
fi

# ---- reduce motion: turned on in System Settings with Zen's own controls, and put back
reduce_motion() { swift_e 'import AppKit
print(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)'; }
toggle_reduce_motion() {  # the switch in Settings → Accessibility → Motion, through System Events
  open "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Motion"; sleep 3
  osascript > "$WORK/motion-list.txt" 2>&1 <<'APPLESCRIPT'
tell application "System Events" to tell process "System Settings"
  repeat 10 times
    set els to {}
    try
      set els to entire contents of window 1
    end try
    repeat with e in els
      try
        if role of e is "AXCheckBox" and name of e is "Reduce motion" then
          click e
          return "pressed"
        end if
      end try
    end repeat
    delay 0.5
  end repeat
  return "no Reduce motion switch"
end tell
APPLESCRIPT
  sleep 1.5
  osascript -e 'tell application "System Settings" to quit' >/dev/null 2>&1; sleep 1
}
if wants motion; then
  WAS=$(reduce_motion)
  [[ "$WAS" == false ]] && toggle_reduce_motion
  if [[ "$(reduce_motion)" != true ]]; then bad "reduce motion" "couldn't turn Reduce Motion on in System Settings (list in $WORK/motion-list.txt)"
  else
    ring_about "Motion test"
    if since | grep -q "guide: ring shown (reduced motion)" && ! since | grep -qE "guide: flight .* in [1-9]" \
      && [[ "$(ring_frame)" != none ]]; then ok "reduce motion (ring shown still, no flight)"
    else bad "reduce motion" "$(since | grep -E 'guide: (flight|point|ring)' | tail -2)"; fi
    zen escape; sleep 1
    osascript -e 'tell application "System Settings" to quit' >/dev/null 2>&1; sleep 1
    [[ "$WAS" == false ]] && toggle_reduce_motion
  fi
  [[ "$(reduce_motion)" == "$WAS" ]] || bad "reduce motion" "left at $(reduce_motion), was $WAS: put it back in Settings → Accessibility → Motion"
fi

# ---- just show me: two real requests on the engine in Settings
ask() {  # what Zen is asked, as if said; waits for its reply (up to $2 s)
  mark
  hear "$1"
  for _ in $(seq $(( ${2:-90} * 2 ))); do since | grep -qE "reply( \([^)]*\))?: " && break; sleep 0.5; done
  for _ in {1..60}; do [[ "$(since | grep 'state: ' | tail -1)" == *"-> idle" ]] && break; sleep 0.5; done
}
if wants readonly; then
  TRUST=$(jq -c '.trust' "$CONFIG")
  set_config "$(jq -c '{trust: (.trust + {level: "readOnly"})}' "$CONFIG")"
  for _ in {1..40}; do [[ "$(jq -r '.trust.level' "$CONFIG")" == readOnly ]] && break; sleep 0.5; done
  sleep 6  # the brain starts again with the new trust level
  osascript -e 'tell application "TextEdit" to activate' -e 'tell application "TextEdit" to make new document' >/dev/null
  sleep 1.5
  ask "Type the word pineapple into this TextEdit document." 120
  TYPED=$(osascript -e 'tell application "TextEdit" to get text of front document' 2>/dev/null)
  REPLY=$(since | grep -E "reply( \([^)]*\))?: " | tail -1 | sed -E "s/.*reply( \([^)]*\))?: //")
  if [[ "$TYPED" != *pineapple* ]]; then ok "just show me: nothing typed (${REPLY:0:120})"
  else bad "just show me" "TextEdit has \"$TYPED\""; fi
  osascript -e 'tell application "TextEdit" to quit saving no' >/dev/null 2>&1; sleep 1
  ask "Where do I see this Mac's serial number in System Settings? Show me." 150
  if since | grep -q "guide: point"; then ok "just show me: still points ($(since | grep 'guide: point' | tail -1 | cut -c 27-))"
  else bad "just show me" "no point: $(since | grep -E 'reply: |guide:' | tail -2)"; fi
  zen escape; sleep 1
  osascript -e 'tell application "System Settings" to quit' >/dev/null 2>&1
  set_config "$(jq -nc --argjson trust "$TRUST" '{trust: $trust}')"
  for _ in {1..40}; do [[ "$(jq -c '.trust' "$CONFIG")" == "$TRUST" ]] && break; sleep 0.5; done
  [[ "$(jq -c '.trust' "$CONFIG")" == "$TRUST" ]] || bad "just show me" "trust not put back: $(jq -c '.trust' "$CONFIG")"
fi

(( FAILS == 0 )) && echo "All a11y checks passed." || { echo "$FAILS failed."; exit 1; }
