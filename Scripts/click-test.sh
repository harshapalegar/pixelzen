#!/bin/zsh
# Clicks every kind of island card in the running PixelZen with real mouse events and reports which buttons
# took the click (see src/swift/app/click-self-test.swift). Needs PixelZen running with Accessibility granted
# and dev hooks on: `defaults write com.pixelzen.app ZenDevHooks -bool true`, then relaunch.
# Moves the pointer; don't touch the mouse for ~40 s. `Scripts/click-test.sh pet` runs only the cases named "pet…".
set -euo pipefail
LOG="$HOME/.pixelzen/zen.log"
START=$(wc -l < "$LOG")
osascript -l JavaScript -e '
ObjC.import("Foundation");
$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
  "com.pixelzen.app.action", $(), $('"$( [[ -n "${1:-}" ]] && print -r -- "{action: \"clickTest\", only: \"$1\"}" || print -r -- '{action: "clickTest"}' )"'), true);' >/dev/null
for _ in {1..240}; do
  tail -n +"$((START + 1))" "$LOG" | grep -q "clicktest: done" && break
  sleep 1
done
RESULT=$(tail -n +"$((START + 1))" "$LOG" | grep "clicktest: done" | sed 's/.*clicktest: done · //')
[[ -n "$RESULT" ]] || { echo "No result: is a local build of PixelZen (./build.sh) running with ZenDevHooks on? Releases have no dev hooks."; exit 1; }
print -r -- "$RESULT" | tr "·" "\n" | sed "s/^ //"
[[ "$RESULT" != *"LOST"* && "$RESULT" != *"NOT FOUND"* && "$RESULT" != *"MOVED"* ]]
