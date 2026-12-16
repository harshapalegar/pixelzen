#!/bin/zsh
# Zen's voice speed (FOUNDATION-PLAN §11, TESTING.md §1): one reply said with each voice, Kokoro and the macOS voice,
# at 1×, 0.75×, 1.25× and 1.5× through the app's own `--say` dev aid (the code replies are spoken with), and how long
# the speech lasts at each speed against 1×: at 1.5× two thirds as long, at 0.75× a third longer. The macOS voice's rate
# moves in steps, so it gets the step nearest each speed (0.77× for 0.75×, 1.48× for 1.5×).
#
#   Scripts/voice-speed-test.sh                              # build/PixelZen.app
#   Scripts/voice-speed-test.sh /Applications/PixelZen.app
#
# Plays nothing aloud and needs no permission; Kokoro's model must be on this Mac (setup downloads it). Each Kokoro run
# loads the model afresh: a few seconds each, up to a minute the first time after a new build.
set -uo pipefail
APP="${1:-$(cd "$(dirname "$0")/.." && pwd)/build/PixelZen.app}"
BIN="$APP/Contents/MacOS/PixelZen"
[[ -x "$BIN" ]] || { echo "✘ no app at $APP"; exit 1; }
OUT="$(mktemp -d -t zen-voice-speed)"
trap 'rm -rf "$OUT"' EXIT
TEXT="Sure, I moved the meeting to Thursday at three. I also told Priya, and she said that works for her."
TOLERANCE=0.08  # each speed's share of 1×'s length may be off by this much of what it should be
FAILED=0

for voice in kokoro macos; do
  echo "$voice"
  base=""
  for speed in 1 0.75 1.25 1.5; do
    line=$("$BIN" --say "$TEXT" "$OUT/$voice-$speed.wav" "$speed" "$voice" 2>/dev/null | grep " s of speech")
    seconds=$(print -r -- "$line" | sed -nE 's/.*→ ([0-9.]+) s of speech.*/\1/p')
    if [[ -z "$seconds" || "$seconds" == "0.00" ]]; then
      print -r -- "  ✘ ${speed}×: no speech (${line:-the app said nothing})"
      FAILED=1
      continue
    fi
    if [[ "$speed" == 1 ]]; then
      base=$seconds
      print -r -- "  ✔ 1×: ${seconds} s"
      continue
    fi
    [[ -n "$base" ]] || { print -r -- "  ✘ ${speed}×: no 1× to compare with"; FAILED=1; continue; }
    verdict=$(awk -v base="$base" -v s="$seconds" -v speed="$speed" -v tol="$TOLERANCE" 'BEGIN {
      heard = base / s; off = heard / speed - 1
      printf "%s %.2f %+.0f%%", (off < -tol || off > tol) ? "fail" : "ok", heard, off * 100 }')
    read -r result heard off <<< "$verdict"
    if [[ "$result" == ok ]]; then
      print -r -- "  ✔ ${speed}×: ${seconds} s, heard as ${heard}× (${off})"
    else
      print -r -- "  ✘ ${speed}×: ${seconds} s, heard as ${heard}× (${off}, more than ±8 %)"
      FAILED=1
    fi
  done
done

(( FAILED )) && { echo "voice speed: FAILED"; exit 1; }
echo "voice speed: all passed"
