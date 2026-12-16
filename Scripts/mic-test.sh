#!/bin/zsh
# Checks the microphone end to end in the running PixelZen: the app opens a mic the way listening does, this script
# plays a sentence through the speakers meanwhile, and the app logs what arrived (format, length, level) and what
# Parakeet heard (src/swift/audio/mic-test.swift). Uses the app's own microphone permission.
# Needs dev hooks on: `defaults write com.pixelzen.app ZenDevHooks -bool true`, then relaunch.
# Usage: Scripts/mic-test.sh [--session] [--file] [mic] [sentence]
#   --session: through the listening session a real listen uses (which words it ends with, Parakeet loading or
#     not), logging every live update ("mictest: live +1.20 s: …"). With
#     `defaults write com.pixelzen.app ZenTestBreakAppleSpeech -bool true` Apple's live words stop at once, as when
#     macOS's speech service quits; `defaults delete com.pixelzen.app ZenTestBreakAppleSpeech` after.
#   --file (with --session): speaks the sentence into a file and plays that into the session instead of the mic, so
#     it works with the lid closed (the built-in mic then sends zeros). `[[slnc 2500]]` in the sentence is a pause.
#   mic: "default" (system default), "builtin", a device UID, or empty for the mic chosen in Settings.
#   MICTEST_SECONDS: how long to listen (default 7; with --file, at least the sentence plus a second).
set -euo pipefail
LOG="$HOME/.pixelzen/zen.log"
SESSION=false
FILE=""
[[ "${1:-}" == "--session" ]] && { SESSION=true; shift; }
[[ "${1:-}" == "--file" ]] && { TMP=$(mktemp -d -t zen-mictest); FILE="$TMP/sentence.wav"; shift; }
MIC="${1:-}"
SENTENCE="${2:-Zen, please open the calendar and check my schedule for tomorrow morning.}"
[[ -n "$FILE" ]] && { say -r 170 -o "$FILE" --file-format=WAVE --data-format=LEI16@16000 "$SENTENCE"; trap 'rm -rf "$TMP"' EXIT; }
START=$(wc -l < "$LOG")
INFO="{action: \"micTest\", seconds: ${MICTEST_SECONDS:-7}, session: $SESSION"
[[ -n "$MIC" ]] && INFO+=", mic: \"$MIC\""
[[ -n "$FILE" ]] && INFO+=", file: \"$FILE\""
INFO+="}"
osascript -l JavaScript -e '
ObjC.import("Foundation");
$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
  "com.pixelzen.app.action", $(), $('"$INFO"'), true);' >/dev/null
if [[ -z "$FILE" ]]; then
  sleep 1.2
  say -r 170 "$SENTENCE"
fi
for _ in {1..200}; do
  tail -n +"$((START + 1))" "$LOG" | grep -q "mictest: done" && break
  sleep 0.5
done
OUT=$(tail -n +"$((START + 1))" "$LOG" | grep -E "mictest:|audio:|stt:|apple speech:|parakeet:")
[[ -n "$OUT" ]] || { echo "No result: is a local build of PixelZen (./build.sh) running with ZenDevHooks on? Releases have no dev hooks."; exit 1; }
print -r -- "$OUT"
print -r -- "$OUT" | grep -qE 'mictest: (session )?heard "..*"'
