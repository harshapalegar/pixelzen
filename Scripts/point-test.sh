#!/bin/zsh
# point_at and the ring that follows its control (SHOW-ME-PLAN §2a, §4a, §5), in the running PixelZen. Each row prints
# OK or what went wrong:
#
#   settings pane    open_settings_pane "General" logs `guide: settings pane General` and lists controls
#   point            point_at on the "About" row rings it: `guide: point element …` and the ring panel holds the row
#   click ends it    a click on the row ends the ring: `guide: ring ended (clicked)`
#   escape ends it   a new ring, then Esc: `guide: ring ended (escape)`
#   follows          a ring on a Finder sidebar row moves with the window: after the window moves 120 pt, the panel has
#                    moved with it (within 4 pt)
#   covered          another app's window over the row hides the ring (`guide: ring hidden (covered)`), and moving it
#                    away shows it again
#   gone             closing the window ends it: `guide: ring ended (gone)`
#   menu             point_at on Finder's File > New Folder opens the menu and answers with ⇧⌘N; Esc closes the menu and
#                    the ring ends (`guide: ring ended (menu closed)`)
#   cpu              while a ring follows a control for 20 s: under 3%; 2 s after it ends: under 0.5%
#
# Needs a local build (./build.sh) running with dev hooks on, Accessibility granted to it, and jq. Uses System
# Settings, Finder and TextEdit, and closes what it opened. Waits for an idle Mac and stops if someone uses it.
# Takes about 90 seconds.
# Usage: Scripts/point-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
PID=$(pgrep -x PixelZen | head -1)
[[ -n "$PID" ]] || { echo "PixelZen isn't running"; exit 1; }
command -v jq >/dev/null || { echo "Needs jq (brew install jq)"; exit 1; }
WORK="$(mktemp -d -t zen-point)"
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
# Zen may say something as a ring ends ("All 3 steps done", "That's gone"): idle starts once it's quiet again and
# other apps' sound is back.
settle() {
  local last
  for _ in {1..150}; do
    last=$(since | grep "state: " | tail -1)
    [[ -z "$last" || "$last" == *"-> idle" ]] && break
    sleep 0.1
  done
  if since | grep -q "ducking: other audio lowered"; then
    for _ in {1..80}; do since | grep -qE "ducking: other audio (restored|back with)" && break; sleep 0.1; done
  fi
  sleep 1
}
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
number_of() {  # $1 listing, $2 label: the [n] of the first line that quotes the label (menu items: "File > label")
  printf '%s\n' "$1" | awk -v want="\"$2\"" -v tail="> $2\"" \
    '(index($0, want) || index($0, tail)) && /^\[[0-9]+\]/ { sub(/^\[/, ""); sub(/\].*/, ""); print; exit }'
}
click_at() {
  swift -e 'import CoreGraphics
let p = CGPoint(x: '"$1"', y: '"$2"')
for t in [CGEventType.leftMouseDown, .leftMouseUp] {
  CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}' 2>/dev/null
}
cpu() {
  local total=0 n=0 v
  for _ in $(seq "$1"); do v=$(ps -o %cpu= -p "$PID" | tr -d ' '); total=$(echo "$total + ${v:-0}" | bc); n=$((n + 1)); sleep 1; done
  echo "scale=2; $total / $n" | bc
}
idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
for _ in {1..60}; do (( $(idle_seconds) >= 10 )) && break; sleep 1; done
(( $(idle_seconds) >= 10 )) || { echo "The Mac is in use; try again when it's idle."; exit 1; }

# settings pane + point
mark
LIST=$(control '{"name":"open_settings_pane","pane":"General"}')
if await "guide: settings pane General" 6 && [[ "$LIST" == *"About"* ]]; then ok "settings pane"; else bad "settings pane" "${LIST:0:200}"; fi
N=$(number_of "$LIST" "About")
mark
control "$(jq -nc --argjson n "${N:-0}" '{name:"point_at",element:$n,caption:"About this Mac"}')" >/dev/null
if await "guide: point element" 3 && [[ "$(ring_frame)" != "none" ]]; then ok "point (element $N)"; else bad "point" "$(since | grep guide: | tail -2)"; fi

# click ends it: click the middle of the ring panel (the row is inside it)
read -r PX PY PW PH <<< "$(ring_frame)"
mark
[[ -n "${PX:-}" && "$PX" != none ]] && click_at $((PX + PW / 2)) $((PY + PH / 2))
await "guide: ring ended (clicked)" 3 && ok "click ends it" || bad "click ends it" "$(since | grep guide: | tail -2)"

# escape ends it
LIST=$(control '{"name":"ui_elements","app":"System Settings"}')
N=$(number_of "$LIST" "General"); [[ -z "$N" ]] && N=$(printf '%s\n' "$LIST" | awk '/^\[[0-9]+\]/ { sub(/^\[/, ""); sub(/\].*/, ""); print; exit }')
control "$(jq -nc --argjson n "${N:-1}" '{name:"point_at",element:$n,caption:"Esc test"}')" >/dev/null
sleep 0.5; mark; zen escape
await "guide: ring ended (escape)" 3 && ok "escape ends it" || bad "escape ends it" "$(since | grep guide: | tail -2)"
osascript -e 'tell application "System Settings" to quit' >/dev/null 2>&1

# follows: a Finder window, ring its sidebar's Downloads row, move the window 120 pt right
osascript -e 'tell application "Finder" to make new Finder window to (path to home folder)' \
  -e 'tell application "Finder" to set bounds of front window to {200, 200, 1000, 700}' \
  -e 'tell application "Finder" to activate' >/dev/null
sleep 1
LIST=$(control '{"name":"ui_elements","app":"Finder"}')
N=$(number_of "$LIST" "Downloads")
control "$(jq -nc --argjson n "${N:-0}" '{name:"point_at",element:$n,caption:"Downloads"}')" >/dev/null
sleep 1.2
read -r AX AY _ _ <<< "$(ring_frame)"
osascript -e 'tell application "Finder" to set bounds of front window to {320, 200, 1120, 700}' >/dev/null
sleep 1
read -r BX BY _ _ <<< "$(ring_frame)"
abs() { echo "${1#-}"; }
if [[ "${AX:-}" == <-> && "${BX:-}" == <-> && "${AY:-}" == <-> && "${BY:-}" == <-> ]] &&
  (( $(abs $(( BX - AX - 120 ))) <= 4 && $(abs $(( BY - AY ))) <= 4 )); then
  ok "follows ($AX,$AY → $BX,$BY)"
else
  bad "follows" "ring at ${AX:-?},${AY:-?} then ${BX:-?},${BY:-?} (wanted +120, 0)"
fi

# cpu while following
C=$(cpu 20)
(( $(echo "$C < 3" | bc) )) && ok "cpu while following ($C%)" || bad "cpu while following" "$C% (limit 3%)"

# covered: TextEdit over the row, then away
# With Stage Manager on, another app's window would take the stage instead of covering the row, so the cover is a
# second Finder window there (the same app stays on stage).
[[ "${BX:-}" == <-> && "${BY:-}" == <-> ]] || { BX=400; BY=300; }
mark
if [[ "$(defaults read com.apple.WindowManager GloballyEnabled 2>/dev/null)" == 1 ]]; then
  COVER=$(osascript -e 'tell application "Finder" to set w to make new Finder window to (path to home folder)' \
    -e "tell application \"Finder\" to set bounds of w to {$((BX - 40)), $((BY - 40)), $((BX + 400)), $((BY + 300))}" \
    -e 'tell application "Finder" to return id of w' 2>/dev/null)
  uncover() { osascript -e "tell application \"Finder\" to set bounds of Finder window id $COVER to {900, 500, 1200, 700}" >/dev/null 2>&1; }
  remove_cover() { osascript -e "tell application \"Finder\" to close Finder window id $COVER" >/dev/null 2>&1; }
else
  osascript -e 'tell application "TextEdit" to activate' -e 'tell application "TextEdit" to make new document' \
    -e "tell application \"TextEdit\" to set bounds of front window to {$((BX - 40)), $((BY - 40)), $((BX + 400)), $((BY + 300))}" >/dev/null 2>&1
  uncover() { osascript -e 'tell application "TextEdit" to set bounds of front window to {1400, 600, 1700, 800}' >/dev/null 2>&1; }
  remove_cover() { osascript -e 'tell application "TextEdit" to quit saving no' >/dev/null 2>&1; }
fi
if await "guide: ring hidden (covered)" 3; then
  uncover
  sleep 1
  [[ "$(ring_frame)" != "none" ]] && ok "covered (hidden, then shown again)" || bad "covered" "didn't come back"
else
  bad "covered" "no 'ring hidden (covered)'"
fi
remove_cover

# gone
mark
osascript -e 'tell application "Finder" to close front window' >/dev/null
await "guide: ring ended (gone)" 3 && ok "gone" || bad "gone" "$(since | grep guide: | tail -2)"
settle
sleep 3  # the island's reply card and Zen's flight home settle
C=$(cpu 5)
(( $(echo "$C < 0.5" | bc) )) && ok "idle after ($C%)" || bad "idle after" "$C% (limit 0.5%)"

# menu
osascript -e 'tell application "Finder" to activate' >/dev/null; sleep 0.6
LIST=$(control '{"name":"ui_elements","app":"Finder","scope":"menu","text":"New Folder"}')
N=$(number_of "$LIST" "New Folder")
R=$(control "$(jq -nc --argjson n "${N:-0}" '{name:"point_at",element:$n,caption:"New Folder"}')")
sleep 0.5; mark
osascript -e 'tell application "System Events" to key code 53' >/dev/null
if [[ "$R" == *"⇧⌘N"* ]] && await "guide: ring ended (menu closed)" 3; then ok "menu (⇧⌘N, closed with Esc)"
else bad "menu" "answer: ${R:0:160}; log: $(since | grep guide: | tail -1)"
fi

(( FAILS == 0 )) && echo "All point checks passed." || { echo "$FAILS failed."; exit 1; }
