#!/bin/zsh
# Show Zen: hold ⌥⌘ and point (SHOW-ME-PLAN §9), in the running PixelZen: a plain ring around what the pointer is on
# (the `flames` dev hook keeps its name; the flames themselves were turned down). Each row prints OK or what went wrong:
#
#   lit            the `flames` dev hook shows the ring at a point: the panel is there, at most 160×160, around the point
#   snapped        snapped to a 200×30 control, the panel holds the control
#   not captured   a screencapture of the panel's area has the same pixels with and without the ring
#   released       `end: release`: the panel is gone within 1 s
#   cancelled      lit again, `end: cancel`: gone within 0.5 s
#   idle after     2 s after: PixelZen's CPU under 0.5%
#   shortcut       ⌥⌘ pressed and let go within 0.15 s: no `show: started` (⌥⌘ shortcuts never flash the ring)
#   chord          ⌥⌘ held 0.7 s: `show: started`; Esc while holding: `show: cancelled (escape)`
#   cpu held       while held 11 s with the pointer moving (8 s measured): at most 4 points above a plain ⌥ talk hold (listening
#                  itself costs tens of percent while Parakeet reads the words; this checks what Show Zen adds)
#
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch), Accessibility for it, Screen Recording for the Terminal (screencapture), and the talk key on ⌥ with
# "Show Zen with ⌥⌘" on. Presses ⌥⌘ and Esc: waits for an idle Mac and stops if someone uses it. Takes about 40 s.
# Usage: Scripts/show-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
PID=$(pgrep -x PixelZen | head -1)
[[ -n "$PID" ]] || { echo "PixelZen isn't running"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build."
  exit 1
}
WORK="$(mktemp -d -t zen-show)"
# `swift -e CODE -- ARGS` reads ARGS as input files on this toolchain, so run CODE from a file instead.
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
frame() {
  rm -f "$WORK/frame"; zen flamesFrame "\"out\": \"$WORK/frame\""
  for _ in {1..30}; do [[ -s "$WORK/frame" ]] && break; sleep 0.1; done; cat "$WORK/frame" 2>/dev/null
}
gone_within() {  # $1 seconds
  for _ in $(seq $(( $1 * 10 ))); do [[ "$(frame)" == "none" ]] && return 0; sleep 0.1; done
  return 1
}
cpu() {
  local total=0 n=0 v
  for _ in $(seq "$1"); do v=$(ps -o %cpu= -p "$PID" | tr -d ' '); total=$(echo "$total + ${v:-0}" | bc); n=$((n + 1)); sleep 1; done
  echo "scale=2; $total / $n" | bc
}
# Keys as the HID would send them: ⌥ (58), ⌘ (55), Esc (53), with the modifier flags held.
keys() {
  swift_e 'import CoreGraphics
import Foundation
let src = CGEventSource(stateID: .hidSystemState)
func key(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
  let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
  e?.flags = flags
  e?.post(tap: .cghidEventTap)
}
// A real keyboard also sets the left-hand device bits (⌥ 0x20, ⌘ 0x08), which Zen checks for the talk key.
let alt = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)
let both = CGEventFlags(rawValue: alt.rawValue | CGEventFlags.maskCommand.rawValue | 0x08)
let hold = Double(CommandLine.arguments.last ?? "0.7") ?? 0.7
let escape = CommandLine.arguments.contains("esc")
let talkOnly = CommandLine.arguments.contains("talk")
key(58, true, alt); usleep(20_000); if !talkOnly { key(55, true, both) }
if escape {
  usleep(UInt32(hold * 1_000_000))
  key(53, true, both); key(53, false, both); usleep(150_000)
} else {
  // Hold, with the pointer drifting so the trail has something to follow.
  let start = CGEvent(source: nil)?.location ?? CGPoint(x: 400, y: 400)
  let steps = max(1, Int(hold / 0.05))
  for i in 0..<steps {
    let p = CGPoint(x: start.x + CGFloat(i % 40) * 3, y: start.y)
    CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(50_000)
  }
}
if !talkOnly { key(55, false, alt) }; usleep(20_000); key(58, false, [])' -- "$@" 2>/dev/null
}
idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
for _ in {1..60}; do (( $(idle_seconds) >= 10 )) && break; sleep 1; done
(( $(idle_seconds) >= 10 )) || { echo "The Mac is in use; try again when it's idle."; exit 1; }

# lit
zen flames '"x": "600", "y": "400"'
sleep 0.5
read -r FX FY FW FH <<< "$(frame)"
if [[ -n "${FX:-}" && "$FX" != none ]] && (( FW <= 160 && FH <= 160 && FX < 600 && FX + FW > 600 && FY < 400 && FY + FH > 400 )); then
  ok "lit ($FX,$FY ${FW}×$FH)"
else
  bad "lit" "panel ${FX:-?} ${FY:-?} ${FW:-?} ${FH:-?}"
fi

# snapped
zen flames '"x": "600", "y": "400", "sx": "500", "sy": "385", "sw": "200", "sh": "30", "kind": "button", "label": "Export…"'
sleep 0.5
read -r SX SY SW SH <<< "$(frame)"
if [[ -n "${SX:-}" && "$SX" != none ]] && (( SX <= 500 && SY <= 385 && SX + SW >= 700 && SY + SH >= 415 )); then
  ok "snapped ($SX,$SY ${SW}×$SH)"
else
  bad "snapped" "panel ${SX:-?} ${SY:-?} ${SW:-?} ${SH:-?} (wanted around 500,385 200×30)"
fi

# not captured
if [[ -n "${SX:-}" && "$SX" != none ]]; then
  screencapture -x -R"$SX,$SY,$SW,$SH" "$WORK/with.png"
  zen flames '"x": "600", "y": "400", "end": "cancel"'
  gone_within 2
  sleep 0.3
  screencapture -x -R"$SX,$SY,$SW,$SH" "$WORK/without.png"
  if python3 - "$WORK/with.png" "$WORK/without.png" <<'PY'
import sys, subprocess, tempfile, os
def raw(p):
    out = tempfile.mktemp(suffix='.bmp')
    subprocess.run(['sips', '-s', 'format', 'bmp', p, '--out', out], capture_output=True)
    data = open(out, 'rb').read(); os.remove(out); return data[54:]
sys.exit(0 if raw(sys.argv[1]) == raw(sys.argv[2]) else 1)
PY
  then ok "not captured"
  else bad "not captured" "the ring shows in a screen capture: $WORK/with.png vs $WORK/without.png"
  fi
fi

# released
zen flames '"x": "600", "y": "400"'
sleep 0.5
zen flames '"x": "600", "y": "400", "end": "release"'
gone_within 1 && ok "released" || bad "released" "still up after 1 s: $(frame)"

# cancelled
zen flames '"x": "600", "y": "400"'
sleep 0.5
zen flames '"x": "600", "y": "400", "end": "cancel"'
for _ in {1..5}; do [[ "$(frame)" == "none" ]] && break; sleep 0.1; done
[[ "$(frame)" == "none" ]] && ok "cancelled" || bad "cancelled" "still up after 0.5 s"

sleep 2
C=$(cpu 5)
(( $(echo "$C < 0.5" | bc) )) && ok "idle after ($C%)" || bad "idle after" "$C% (limit 0.5%)"

# shortcut: a quick ⌥⌘ never lights them
mark
keys 0.15
sleep 0.8
since | grep -q "show: started" && bad "shortcut" "a 0.15 s ⌥⌘ showed the ring" || ok "shortcut (no ring)"
sleep 1

# chord: held, then Esc
mark
keys esc 0.7
if await "show: started" 2 && await "show: cancelled (escape)" 2; then ok "chord (started, cancelled with Esc)"
else bad "chord" "$(since | grep -E 'show:|dictation|heard' | tail -3)"
fi
sleep 2

# cpu while held, against a plain talk hold with the same pointer movement
keys talk 11 &
KEYS=$!
sleep 1.5
BASE=$(cpu 8)
wait $KEYS
sleep 3
mark
keys 11 &
KEYS=$!
sleep 1.5
C=$(cpu 8)
wait $KEYS
(( $(echo "$C - $BASE < 4" | bc) )) && ok "cpu held ($C% vs $BASE% for plain talk)" \
  || bad "cpu held" "$C% vs $BASE% for plain talk (limit 4 points more)"
# What was "said" with nothing to say is let go quietly; the ring ends either way.
sleep 2
[[ "$(frame)" == "none" ]] || zen flames '"end": "cancel"'

(( FAILS == 0 )) && echo "All show checks passed." || { echo "$FAILS failed."; exit 1; }
