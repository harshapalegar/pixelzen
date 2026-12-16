#!/bin/zsh
# Checks how conversations end, in the running PixelZen (docs/zen/EXIT-PLAN.md). Each case is said to Zen through the
# dev hook, as if spoken (or heard in a follow-up window), and the log must show what Zen did: answered "thanks" on the
# Mac without the AI, and listened after a reply except when you said you were done. Zen speaks aloud.
# Needs dev hooks on: `defaults write com.pixelzen.app ZenDevHooks -bool true`, then relaunch.
# Usage: Scripts/exit-test.sh [--local]   --local: only the cases that never reach the AI (nothing used from the plan).
set -uo pipefail
LOG="$HOME/.pixelzen/zen.log"
LOCAL_ONLY=0
[[ "${1:-}" == "--local" ]] && LOCAL_ONLY=1
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
FAILED=0

# say <text> [followUp]: hands Zen the words as if it had just heard them.
say_to_zen() {
  ZEN_SAY="$1" ZEN_FOLLOW_UP="${2:-false}" osascript -l JavaScript -e '
ObjC.import("Foundation");
var env = $.NSProcessInfo.processInfo.environment;
var info = $.NSMutableDictionary.alloc.init;
info.setObjectForKey(env.objectForKey("ZEN_SAY"), "text");
info.setObjectForKey($.NSNumber.numberWithBool(true), "instant");
info.setObjectForKey($.NSNumber.numberWithBool(env.objectForKey("ZEN_FOLLOW_UP").js == "true"), "followUp");
$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
  "com.pixelzen.app.say", $(), info, true);' >/dev/null
}

# check <name> <text> <followUp> <expected regex> <seconds> [forbidden regex]: says it, then waits for the expected
# line; the forbidden one must not appear before Zen settles (2.5 s after the expected line).
check() {
  local name="$1" text="$2" followUp="$3" expected="$4" seconds="$5" forbidden="${6:-}"
  local start=$(wc -l < "$LOG") found=0 lines
  say_to_zen "$text" "$followUp"
  for _ in $(seq 1 $((seconds * 2))); do
    sleep 0.5
    tail -n +"$((start + 1))" "$LOG" | grep -qE -e "$expected" && { found=1; break; }
  done
  (( found )) && sleep 2.5
  lines=$(tail -n +"$((start + 1))" "$LOG" | grep -E "heard|closer|reply|follow-up|turn [0-9]|-> listening|-> speaking|small talk|quick:")
  if (( found )) && { [[ -z "$forbidden" ]] || ! print -r -- "$lines" | grep -qE -e "$forbidden"; }; then
    print -r -- "PASS  $name"
  else
    FAILED=1
    print -r -- "FAIL  $name (expected /$expected/${forbidden:+, not /$forbidden/})"
  fi
  print -r -- "$lines" | sed 's/^\[[^]]*\] /      /' | cut -c1-170
}

NO_AI='turn [0-9]+ \[|-> listening\('
check "thank you" "Thank you." false 'closer \[thanks\]: "' 5 "$NO_AI"
check "okay, thank you, you can go" "Okay, thank you, you can go." true 'closer \[ack\+dismiss\+thanks\]: "' 5 "$NO_AI"
check "call you if I need anything" \
  "Sure, I will uh um call you if I need anything. Thank you. You can take a rest." true \
  'closer \[dismiss\+thanks\]: "' 5 "$NO_AI"
check "shut up and leave" "Shut the fuck up and leave." true 'closer \[dismiss\+rude\]: quiet' 5 "$NO_AI"
check "nothing else now" "Nothing else now." true 'closer \[done\]: "' 5 "$NO_AI"
check "good night" "Good night, Zen." false 'closer \[farewell\]: "Good night\."' 5 "$NO_AI"
check "hesitation only" "Hmm." true 'heard \[followUp\]: Hmm' 3 "$NO_AI|closer"

if (( ! LOCAL_ONLY )); then
  check "a reply: Zen listens for a follow-up" "What is 12 times 12?" false 'follow-up: listening \(no question, always' 60
  check "thanks, then a request" "Thanks. What is 3 plus 4?" false \
    'closer around a request: "What is 3 plus 4\?"' 60
  sleep 8  # its reply
  check "a request, that's all" "What is 7 plus 5, that's all." false \
    "follow-up: skipped \(you said you're done\)" 60 '-> listening\('
  check "Zen asks: it listens" "Ask me what my favorite color is, as a question, and wait for my answer." false \
    'follow-up: listening \(Zen asked' 60
  check "no thanks, in the follow-up window" "No thanks." true 'closer \[decline\+done\+thanks\]: "' 5 "$NO_AI"
  check "how are you: no question back" "How are you?" false 'follow-up: listening \(no question' 60
fi
exit $FAILED
