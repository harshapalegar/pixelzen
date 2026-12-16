#!/bin/zsh
# The same requests, sent to the running Zen one after another, then the latency report for just those turns: run it
# before and after a change to see what the change did (docs/zen/SPEED-PLAN.md R1).
#
#   Scripts/voice-bench.sh                # chat, questions and quick commands (Zen says the replies aloud)
#   Scripts/voice-bench.sh --with-screen  # also two computer-use requests: Zen takes the mouse for a minute
#
# Needs Zen running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`, then relaunch). The
# requests go in as typed, so the report starts at sending: the pause and speech-to-text aren't in it. It uses a few
# small requests' worth of your plan.
set -euo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
REQUESTS=(
  "Thanks, that's all for now."
  "How are you doing today?"
  "What is the capital of Australia?"
  "How many minutes are there in a week?"
  "What time is it?"
  "How much battery do I have?"
)
if [[ "${1:-}" == "--with-screen" ]]; then
  REQUESTS+=(
    "Open Calculator and use its buttons to work out 12 times 34, then tell me the result."
    "Open YouTube in Chrome and search for lofi music, but don't play anything."
  )
fi
pgrep -qf "PixelZen.app/Contents/MacOS/PixelZen" || { echo "Zen isn't running."; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build (./build.sh: releases have none)."
  exit 1
}

START=$(wc -l < "$LOG")
post() {
  osascript -l JavaScript -e "
ObjC.import('Foundation');
\$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
  'com.pixelzen.app.say', \$(), \$({text: $(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"), instant: true}), true);" >/dev/null
}
# Waits until a line matching $1 appears after line $2 (at most $3 seconds).
wait_for() {
  local deadline=$((SECONDS + $3))
  while (( SECONDS < deadline )); do
    tail -n +"$(( $2 + 1 ))" "$LOG" | grep -qE "$1" && return 0
    sleep 0.5
  done
  return 1
}

for request in "${REQUESTS[@]}"; do
  BEFORE=$(wc -l < "$LOG")
  print -r -- "→ $request"
  post "$request"
  # Answered: a timed turn, a quick command or small talk; then Zen is idle again (done speaking and listening).
  if ! wait_for '\] (turn [0-9]+ \[|quick: |small talk: )' "$BEFORE" 120; then
    echo "  no answer in 120 s"
    continue
  fi
  wait_for 'state: .* -> idle' "$BEFORE" 30 || true
  tail -n +"$(( BEFORE + 1 ))" "$LOG" | grep -E '\] (turn [0-9]+ \[|quick: |small talk: |steps: )' | sed 's/^\[[^]]*\] /  /'
  sleep 1
done

EXCERPT=$(mktemp -t zen-bench)
tail -n +"$(( START + 1 ))" "$LOG" > "$EXCERPT"
echo
Scripts/latency-report.sh 0 "$EXCERPT" | sed '/^heard → reply/,$d'
rm -f "$EXCERPT"
