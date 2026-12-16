#!/bin/zsh
# Checks "Hey Zen" in the running PixelZen (docs/zen/WAKE-PLAN.md). Speaks each phrase with `say` through the
# speakers, for the Mac's own mic, and reads zen.log for what Zen did. Needs: the wake word on (Settings → Voice),
# the lid open with the sound on the Mac's speakers, and Other apps set to "Nothing" (ducking would turn `say` down
# once Zen starts listening). Zen answers aloud; the time and date questions need no AI.
# Usage: Scripts/wake-test.sh [--negatives] [--soft]   --negatives: only the phrases that must not wake it.
# --soft: everything said quietly, as at a desk (afplay at 15%): Parakeet once made words of the room around a soft
# call ("He's in the middle of the year."), and cutting the read to the sound must not wake Zen on other words.
set -uo pipefail
LOG="$HOME/.pixelzen/zen.log"
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
FAILED=0
VOICE="${ZEN_TEST_VOICE:-Samantha}"
NEGATIVES=0
SOFT=0
for arg in "$@"; do
  case "$arg" in
    --negatives) NEGATIVES=1 ;;
    --soft) SOFT=1 ;;
    *) echo "usage: Scripts/wake-test.sh [--negatives] [--soft]"; exit 2 ;;
  esac
done
SOFT_FILE="${TMPDIR:-/tmp}/zen-wake-test.aiff"
trap 'rm -f "$SOFT_FILE"' EXIT

# Says a phrase through the speakers, quietly with --soft.
speak() {
  if (( SOFT )); then
    say -v "$VOICE" -o "$SOFT_FILE" "$1" && afplay -v 0.15 "$SOFT_FILE"
  else
    say -v "$VOICE" "$1"
  fi
}

# Zen is at rest: idle with nothing heard since (a request heard goes on working while idle), and "Hey Zen" listens.
is_at_rest() {
  local last=$(grep -nE "state: " "$LOG" | tail -1)
  [[ "$last" == *"-> idle" ]] || return 1
  # "] heard [" only: other lines quote it too ("hear test: heard [followUp]: …").
  tail -n +$((${last%%:*} + 1)) "$LOG" | grep -qF "] heard [" && return 1
  grep -E "wake: (listening for|paused|off)" "$LOG" | tail -1 | grep -q "listening for"
}

# Waits until Zen is at rest, and still is a moment later (a reply's follow-up window has closed).
wait_ready() {
  for _ in {1..120}; do
    if is_at_rest; then
      sleep 1.2
      if is_at_rest; then sleep 0.5; return 0; fi
    fi
    sleep 0.5
  done
  echo "      (Zen didn't settle: $(grep -E 'state: ' "$LOG" | tail -1))"
}

# check <name> <expected regex> <seconds> <forbidden regex> <phrase> [<pause> <phrase>…]
check() {
  local name="$1" expected="$2" seconds="$3" forbidden="$4"
  shift 4
  wait_ready
  local start=$(wc -l < "$LOG") found=0 lines
  while (( $# )); do
    speak "$1"
    shift
    if (( $# )); then sleep "$1"; shift; fi
  done
  for _ in $(seq 1 $((seconds * 2))); do
    sleep 0.5
    tail -n +"$((start + 1))" "$LOG" | grep -qE -e "$expected" && { found=1; break; }
  done
  (( found )) && sleep 1
  lines=$(tail -n +"$((start + 1))" "$LOG" | grep -E "wake:|heard \[|quick:|closer|listening: no speech|turn [0-9]")
  if (( found )) && { [[ -z "$forbidden" ]] || ! print -r -- "$lines" | grep -qE -e "$forbidden"; }; then
    print -r -- "PASS  $name"
  else
    FAILED=1
    print -r -- "FAIL  $name (expected /$expected/${forbidden:+, not /$forbidden/})"
  fi
  print -r -- "$lines" | sed 's/^\[[^]]*\] /      /' | cut -c1-170
}

# A phrase that must not wake Zen: nothing for a few seconds after it.
never() {
  local name="$1" phrase="$2"
  wait_ready
  local start=$(wc -l < "$LOG")
  speak "$phrase"
  sleep 3
  local lines=$(tail -n +"$((start + 1))" "$LOG" | grep -E "wake: heard|heard \[")
  if [[ -z "$lines" ]]; then
    print -r -- "PASS  $name"
  else
    FAILED=1
    print -r -- "FAIL  $name (woke)"
    print -r -- "$lines" | sed 's/^\[[^]]*\] /      /' | cut -c1-170
  fi
}

grep -E "wake: (listening for|paused|off)" "$LOG" | tail -1 | grep -q "listening for" \
  || { echo "\"Hey Zen\" isn't listening: $(grep -E 'wake: ' "$LOG" | tail -1)"; exit 1; }

never "zen gardens" "I really love the zen gardens in Kyoto."
never "then send it" "Then send it over to me when you can."
never "hey Jen" "Hey Jen, how are you doing today?"
never "Ben" "Ben said he would be here by noon."
never "zen mid-sentence" "We talked about how to stay zen at work."
never "it's on (sounds like the phrase said alone)" "It's on."
never "he's in the kitchen" "He's in the kitchen."
VOICE=Rishi never "Indian English: he's in the middle of the room" "He's in the middle of the room."
VOICE=Rishi never "Indian English: then send it" "Then send it over to me when you can."

if (( ! NEGATIVES )); then
  check "one breath: hey Zen, what time is it" 'quick: time|heard \[manual\]: .*time' 25 'wake: dismissed' \
    "Hey Zen, what time is it?"
  check "said quickly: hey Zen, what's the time" 'quick: time|heard \[manual\]: .*time' 25 'wake: dismissed' \
    "[[rate 250]] Hey Zen, what's the time?"
  check "short: hey Zen, battery" 'quick: battery|heard \[manual\]: .*battery' 20 'wake: dismissed' \
    "Hey Zen, battery."
  check "hey Zen, a pause, then the request" 'quick: (date|day)|heard \[manual\]: .*da(te|y)' 25 'wake: dismissed' \
    "Hey Zen." 1.6 "What's the date today?"
  check "hey Zen alone: dismissed when nothing follows" 'wake: dismissed' 20 'heard \[manual\]: .+' \
    "Hey Zen."
  never "the name alone (relaxed is off)" "Zen, what time is it?"
  # An Indian English voice: Parakeet reads its "Hey Zen" said alone as "He's in." (WakePhrase.isSaidAlone).
  VOICE=Rishi check "Indian English: hey Zen, a pause, then the request" 'quick: (date|day)|heard \[manual\]: .*da(te|y)' \
    25 'wake: dismissed' "Hey Zen." 1.6 "What's the date today?"
fi
exit $FAILED
