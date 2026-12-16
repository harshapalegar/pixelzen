#!/bin/zsh
# Drives Zen's pointer (the overlay that stands in for the system pointer while Zen works) inside the running dev
# build, with no brain, no click and no microphone. Needs a local build with dev hooks on
# (`defaults write com.pixelzen.app ZenDevHooks -bool true`).
# Usage: Scripts/pointer-test.sh <do> [key=value ...]
#   Scripts/pointer-test.sh begin
#   Scripts/pointer-test.sh move x=600 y=400
#   Scripts/pointer-test.sh reach x=500 y=300 w=120 h=32 kind=press
#   Scripts/pointer-test.sh capture on=1     # let screenshots see the overlay (checking by eye)
#   Scripts/pointer-test.sh tour             # a scripted run: begin, glide, press, reach, type, rest
set -euo pipefail
SCRIPT='function run(argv) {
  ObjC.import("Foundation")
  const keys = [$("action")], values = [$("pointer")]
  for (const pair of argv) {
    const at = pair.indexOf("=")
    keys.push($(pair.slice(0, at))); values.push($(pair.slice(at + 1)))
  }
  const info = $.NSDictionary.dictionaryWithObjectsForKeys($(values), $(keys))
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    "com.pixelzen.app.action", $(), info, true)
}'
post() { osascript -l JavaScript -e "$SCRIPT" "$@" >/dev/null; }
if [[ "${1:-}" == tour ]]; then
  post do=begin; sleep 0.4
  for i in {0..30}; do post do=move x=$((300 + i * 20)) y=$((300 + i * 8)); sleep 0.016; done
  post do=press x=900 y=540; sleep 0.6
  post do=reach x=400 y=200 w=140 h=30 kind=press; sleep 0.8
  post do=reach x=600 y=500 w=300 h=26 kind=type; sleep 0.5
  post do=type; sleep 0.6
  post do=rest
  exit 0
fi
DO="${1:?usage: Scripts/pointer-test.sh <do> [key=value ...]}"
shift
post do="$DO" "$@"
