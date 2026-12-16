#!/bin/zsh
# Checks that Zen doesn't take the Mac's own sound for you (docs/zen/HEARING-THE-MAC.md), in the running PixelZen, lid
# open or closed. A listen hears files in place of the mic (src/swift/app/controller.swift, `testListen`) while the Mac
# really plays the "Mac" sentence, quietly, with afplay: the tap that lowers other apps records it, as it would a song
# or a video. Nothing goes to the AI; the result is the "hear test: heard" line.
# Needs dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`, then relaunch) and System Audio
# Recording granted, with Parakeet and Silero loaded.
# Usage: Scripts/hear-test.sh [--manual] "<what the Mac plays>" ["<what you say>"]
#   Only the Mac's sentence: the mic hears just the Mac (a third as loud, a moment later): expect nothing heard.
#   Both: you over the Mac: expect your words, without the Mac's.
#   --manual: a listen begun with the talk key; the default is a follow-up.
#   HEAR_TEST_VOLUME: afplay's volume (default 0.05: the tap reads the sound before the Mac's own volume).
set -euo pipefail
LOG="$HOME/.pixelzen/zen.log"
MODE=followUp
[[ "${1:-}" == "--manual" ]] && { MODE=manual; shift; }
MAC="${1:?the Mac's sentence}"
YOU="${2:-}"
TMP=$(mktemp -d -t zen-heartest)
trap 'rm -rf "$TMP"' EXIT
# The Mac's sentence starts after a pause, so the tap (made as the listen starts) is up before it.
say -o "$TMP/mac.wav" --file-format=WAVE --data-format=LEI16@16000 "[[slnc 1200]] $MAC"
INFO="{action: \"hearTest\", mode: \"$MODE\", mix: \"$TMP/mac.wav\""
if [[ -n "$YOU" ]]; then
  say -v Rishi -o "$TMP/you.wav" --file-format=WAVE --data-format=LEI16@16000 "[[slnc 1000]] $YOU" 2>/dev/null \
    || say -o "$TMP/you.wav" --file-format=WAVE --data-format=LEI16@16000 "[[slnc 1000]] $YOU"
  INFO+=", file: \"$TMP/you.wav\""
fi
INFO+="}"
START=$(wc -l < "$LOG")
# The Mac plays first, as the speakers do before the mic hears them.
afplay -v "${HEAR_TEST_VOLUME:-0.05}" "$TMP/mac.wav" &
PLAYER=$!
sleep 0.25
osascript -l JavaScript -e '
ObjC.import("Foundation");
$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
  "com.pixelzen.app.action", $(), $('"$INFO"'), true);' >/dev/null
for _ in {1..120}; do
  tail -n +"$((START + 1))" "$LOG" | grep -qE "hear test: (heard|busy)|hear test: .*(error|couldn)" && break
  sleep 0.5
done
wait $PLAYER 2>/dev/null || true
OUT=$(tail -n +"$((START + 1))" "$LOG" | grep -E "hear test:|pause read:|heard \[|ducking:")
[[ -n "$OUT" ]] || { echo "No result: is a local build of PixelZen (./build.sh) running with ZenDevHooks on? Releases have no dev hooks."; exit 1; }
print -r -- "$OUT"
