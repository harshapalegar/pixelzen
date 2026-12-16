#!/bin/zsh
# Runs one computer-control action inside the running PixelZen (which holds the Accessibility and Screen Recording
# grants) and prints its result, as the brain would get it. Screenshots are saved next to the result file.
# Needs dev hooks on: `defaults write com.pixelzen.app ZenDevHooks -bool true`, then relaunch.
# Usage: Scripts/control-test.sh '<ControlAction JSON>' [result file]
#   Scripts/control-test.sh '{"name":"ui_elements","app":"Google Chrome"}'
#   Scripts/control-test.sh '{"name":"press","element":3}'
#   Scripts/control-test.sh '{"name":"screenshot"}' /tmp/shot.txt
set -euo pipefail
JSON="${1:?usage: Scripts/control-test.sh <ControlAction JSON> [result file]}"
OUT="${2:-${TMPDIR:-/tmp}/zen-control-result.txt}"
rm -f "$OUT"
SCRIPT='function run(argv) {
  ObjC.import("Foundation")
  const info = $.NSDictionary.dictionaryWithObjectsForKeys(
    $([$(argv[0]), $(argv[1]), $("control")]), $([$("json"), $("out"), $("action")]))
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    "com.pixelzen.app.action", $(), info, true)
}'
osascript -l JavaScript -e "$SCRIPT" "$JSON" "$OUT" >/dev/null
for _ in {1..300}; do
  [[ -s "$OUT" ]] && break
  sleep 0.1
done
[[ -s "$OUT" ]] || { echo "No result: is a local build of PixelZen (./build.sh) running with ZenDevHooks on? Releases have no dev hooks."; exit 1; }
cat "$OUT"
