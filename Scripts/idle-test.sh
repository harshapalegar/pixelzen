#!/bin/zsh
# What Zen costs while nothing happens, in the running dev build (TESTING.md 11b): idle, with a card that waits for you
# (FOUNDATION-PLAN §11), and with that card over a running task's pill. CPU from `ps` over a while, and which of
# Zen's windows redrew (dev hook `countLayouts`): at rest nothing may redraw. The card is a silent preview (no
# speech, no buttons) and the task a pretend one, so nothing reaches the brain.
#
# Needs a local build (./build.sh) running for a minute or more (speech models warm up at first), with dev hooks on
# (`defaults write com.pixelzen.app ZenDevHooks -bool true`, then relaunch). Leave the Mac alone for its 2 minutes.
# Usage: Scripts/idle-test.sh
set -uo pipefail
LOG="$HOME/.pixelzen/zen.log"
APP_PATH="${APP_PATH:-$(cd "$(dirname "$0")/.." && pwd)/build/PixelZen.app}"
APP=$(pgrep -f "$APP_PATH/Contents/MacOS/PixelZen" | head -1)
BRAIN=$(pgrep -f "$APP_PATH/Contents/Resources/brain/zen-brain" | head -1)
[[ -n "$APP" ]] || { echo "✘ the dev build isn't running ($APP_PATH)"; exit 1; }
FAILED=0
ok() { print -r -- "  ✔ $1"; }
fail() { print -r -- "  ✘ $1"; FAILED=1; }

post() {  # notification name, then key value pairs
  osascript -l JavaScript - "$@" <<'EOF' >/dev/null
ObjC.import('Foundation')
function run(argv) {
	const info = {}
	for (let i = 1; i + 1 < argv.length; i += 2) info[argv[i]] = argv[i + 1]
	$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
		argv[0], $(), $(info), true)
}
EOF
}
action() { post com.pixelzen.app.action action "$@"; }
# CPU seconds a process has used ([[dd-]hh:]mm:ss.cc).
cpu() { ps -o time= -p "$1" 2>/dev/null | tr -d ' ' | awk -F'[:-]' '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; print s }'; }
# The log's lines since $START that match.
since() { tail -n +"$((START + 1))" "$LOG" | grep -E -- "$1"; }

# measure <seconds>: the app's and the brain's CPU (%) and the windows that redrew, over that long. Sets CPU_APP,
# CPU_BRAIN and LAYOUTS ("none", or "window: count, …").
measure() {
  START=$(wc -l < "$LOG")
  action countLayouts seconds "$1"
  local a0=$(cpu $APP) b0=$(cpu ${BRAIN:-0})
  sleep "$1"
  local a1=$(cpu $APP) b1=$(cpu ${BRAIN:-0})
  CPU_APP=$(awk -v a="$a0" -v b="$a1" -v s="$1" 'BEGIN { printf "%.2f", (b - a) * 100 / s }')
  CPU_BRAIN=$(awk -v a="${b0:-0}" -v b="${b1:-0}" -v s="$1" 'BEGIN { printf "%.2f", (b - a) * 100 / s }')
  for _ in {1..20}; do since "dev layouts" >/dev/null && break; sleep 0.25; done
  LAYOUTS=$(since "dev layouts" | tail -1 | sed -E 's/.*dev layouts in [0-9]+ s: //')
}

# judge <what>: at rest nothing redraws, and the app stays under 1.5 % (it idles near 0.3 %).
judge() {
  local said="app $CPU_APP %, brain $CPU_BRAIN %, redrawn: $LAYOUTS"
  if [[ "$LAYOUTS" == "none" ]] && awk -v c="$CPU_APP" 'BEGIN { exit !(c < 1.5) }'; then ok "$1: $said"; else fail "$1: $said"; fi
}

START=$(wc -l < "$LOG")
action state
sleep 1
since "dev state" | tail -1 | grep -q "state=idle" || { echo "✘ Zen is busy (it must be idle to measure)"; exit 1; }
# A notice still up from what ran before (it hides after 10 s, e.g. "Zen is using your screen") isn't rest.
for _ in {1..20}; do
  START=$(wc -l < "$LOG"); action state; sleep 0.8
  since "dev state" | tail -1 | grep -q "bar=notice" || break
done

echo "Idle"
measure 30
judge "nothing on screen"

echo "A card that waits for you"
post com.pixelzen.app.previewHUD phase moment status "Idle check" text "A card that waits for you." seconds 40
sleep 12  # Zen is lively for the first 10 s of a card
measure 20
judge "the card, once Zen has settled"
sleep 10

echo "A card over a running task"
action task job tidle name "Idle check" status running engine claude
sleep 2
post com.pixelzen.app.previewHUD phase moment status "Idle check" text "A card over a running task." seconds 40
sleep 12
measure 20
judge "the card, with the task's pill hidden behind it"
action task job tidle name "Idle check" status gone engine claude
sleep 10

(( FAILED )) && { echo "✘ Some checks failed"; exit 1; }
echo "✓ All checks passed"
