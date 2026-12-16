#!/bin/zsh
# What this thread sent (SHOW-ME-PLAN §1.2.1 L), in the running PixelZen, through real requests on the engine in
# Settings. Each row prints OK or what went wrong:
#
#   screenshot       "take a screenshot…": ~/.pixelzen/sent.jsonl gets a screenshot (or window) line under the
#                    conversation's thread (~/.pixelzen/session_id) with the app in front
#   password window  the same with Keychain Access in front: the line names the window it blacked out
#   document         "summarize this document" with a text file open in TextEdit: a document line with its name
#   no picture       a request that needs no screen ("what's 12 times 12?") adds no line
#
# Needs a local build (./build.sh) running with dev hooks on, Screen Recording + Accessibility granted to it, and jq.
# Opens TextEdit and Keychain Access and closes them again. Four requests; takes about 2–4 minutes.
# Usage: Scripts/sent-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
SENT="$HOME/.pixelzen/sent.jsonl"
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
command -v jq >/dev/null || { echo "Needs jq (brew install jq)"; exit 1; }
WORK="$(mktemp -d -t zen-sent)"
POST="$WORK/post.js"
cat > "$POST" <<'JS'
function run(argv) {
  ObjC.import("Foundation")
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    argv[0], $(), $(JSON.parse(argv[1])), true)
}
JS
FAILS=0
ok() { echo "OK    $1"; }
bad() { echo "FAIL  $1: $2"; FAILS=$((FAILS + 1)); }
mark() { START=$(wc -l < "$LOG" | tr -d ' '); LINES=$( [[ -e "$SENT" ]] && wc -l < "$SENT" | tr -d ' ' || echo 0); }
since() { tail -n +"$((START + 1))" "$LOG"; }
new_lines() { [[ -e "$SENT" ]] && tail -n +"$((LINES + 1))" "$SENT"; }
ask() {  # Zen hears $1 as if said, and this waits for its reply (up to $2 s) and for the ledger to be written
  mark
  osascript -l JavaScript "$POST" com.pixelzen.app.say "$(jq -nc --arg text "$1" '{text: $text, instant: true}')" >/dev/null
  for _ in $(seq $(( ${2:-120} * 2 ))); do since | grep -qE "reply( \([^)]*\))?: " && break; sleep 0.5; done
  for _ in {1..60}; do [[ "$(since | grep 'state: ' | tail -1)" == *"-> idle" ]] && break; sleep 0.5; done
  sleep 2
}
idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
for _ in {1..60}; do (( $(idle_seconds) >= 10 )) && break; sleep 1; done
(( $(idle_seconds) >= 10 )) || { echo "The Mac is in use; try again when it's idle."; exit 1; }

# screenshot
osascript -e 'tell application "Finder" to activate' >/dev/null; sleep 1
ask "Take a screenshot of my screen and tell me in five words which app is in front." 150
SESSION=$(cat "$HOME/.pixelzen/session_id" 2>/dev/null)
LINE=$(new_lines | jq -c --arg s "$SESSION" 'select(.sessionId == $s and (.kind == "screenshot" or .kind == "window"))' 2>/dev/null | head -1)
if [[ -n "$LINE" ]]; then ok "screenshot ($LINE)"
else bad "screenshot" "no line for thread $SESSION; new: $(new_lines | head -3); log: $(since | grep -E 'reply: |control' | tail -2)"; fi

# password window
open -a "Keychain Access"; sleep 3
osascript -e 'tell application "Keychain Access" to activate' >/dev/null 2>&1; sleep 1
ask "Take a screenshot and tell me in a few words what's on my screen." 150
LINE=$(new_lines | jq -c 'select((.redactedWindows | length) > 0)' 2>/dev/null | head -1)
if [[ "$LINE" == *"Keychain Access"* || "$LINE" == *"a password prompt"* ]]; then ok "password window ($LINE)"
else bad "password window" "new: $(new_lines | head -3); log: $(since | grep -E 'privacy:|reply: ' | tail -2)"; fi
osascript -e 'tell application "Keychain Access" to quit' >/dev/null 2>&1; sleep 1

# document
DOC="$WORK/zen-sent-test-notes.txt"
for i in {1..40}; do print "Line $i: the quarterly plan says the blue team ships the mapping feature in week $i."; done > "$DOC"
open -a TextEdit "$DOC"; sleep 2
osascript -e 'tell application "TextEdit" to activate' >/dev/null; sleep 1
ask "Summarize this document in one sentence." 150
LINE=$(new_lines | jq -c 'select(.kind == "document")' 2>/dev/null | head -1)
if [[ "$LINE" == *"zen-sent-test-notes"* ]]; then ok "document ($LINE)"
else bad "document" "new: $(new_lines | head -3); log: $(since | grep -E 'document|reply: ' | tail -2)"; fi
osascript -e 'tell application "TextEdit" to quit saving no' >/dev/null 2>&1; sleep 1

# no picture
ask "What's 12 times 12? Just the number." 90
if [[ -z "$(new_lines)" ]]; then ok "no picture, no line"
else bad "no picture" "new lines: $(new_lines | head -2)"; fi

(( FAILS == 0 )) && echo "All sent checks passed." || { echo "$FAILS failed."; exit 1; }
