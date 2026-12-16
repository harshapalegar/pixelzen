#!/bin/zsh
# A three-step System Settings walkthrough (SHOW-ME-PLAN §6), in the running PixelZen. Each row prints OK or what went wrong:
#
#   settings pane    open General and find the About row with ui_elements
#   plan accepted    guide_steps answers "Walkthrough ready" and logs `guide: walkthrough step 1 of 3`
#   step 1 ring      point_at rings About; ringFrame shows a panel around the row
#   click advances   click inside About; the ring ends (clicked) and step 2 becomes current
#   journal          the journal contains this plan at step 1 and its completed-step record at step 2
#   next / back      inject each command and watch the index go 2 → 3 → 2
#   detour / resume  leave Settings for Finder for 11 s, then return; step 2 pauses and resumes
#   finish           complete the remaining steps and see `guide: walkthrough finished (3 done, 0 skipped)`
#   idle after       once Zen is quiet and its cards have gone, PixelZen averages under 0.5% CPU
#   journal removed the app removed the journal on finish
#
# Needs a running local build with dev hooks on, PixelZen Accessibility, Terminal permission to post a click, and jq.
# Waits for an idle Mac and stops if someone uses it. Quits System Settings if this script opened it.
# Usage: Scripts/walkthrough-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
JOURNAL="$HOME/.pixelzen/walkthrough.jsonl"
SETTINGS=com.apple.systempreferences
PID=$(pgrep -x PixelZen | head -1)
[[ -n "$PID" ]] || { echo "PixelZen isn't running"; exit 1; }
command -v jq >/dev/null || { echo "Needs jq (brew install jq)"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Needs a local build running with ZenDevHooks on."
  exit 1
}
WORK=$(mktemp -d -t zen-walkthrough) || exit 1
# `swift -e CODE -- ARGS` reads ARGS as input files on this toolchain, so run CODE from a file instead.
swift_e() {
  local code="$1" file="$WORK/run-$RANDOM.swift"; shift; [[ "${1:-}" == -- ]] && shift
  printf '%s\n' "$code" > "$file" && swift "$file" "$@"
}
POST="$WORK/post.js"
ID=$(uuidgen)
JOB="walkthrough-test-$ID"
FAILS=0
OPENED_SETTINGS=0
INTERRUPTED=0
FRONT=""

ok() { echo "OK    $1"; }
bad() { echo "FAIL  $1: $2"; FAILS=$((FAILS + 1)); }
summary() { (( FAILS == 0 )) && echo "All walkthrough checks passed." || { echo "$FAILS failed."; exit 1; }; }
post() { osascript -l JavaScript "$POST" "$1" "$2" >/dev/null; }
zen() { post com.pixelzen.app.action "{\"action\": \"$1\"${2:+, $2}}"; }
hear() { post com.pixelzen.app.say "{\"text\": \"$1\", \"instant\": true}"; }
front_id() { lsappinfo info -only bundleid "$(lsappinfo front)" | sed -n 's/.*"CFBundleIdentifier"="\(.*\)".*/\1/p'; }
idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
stop_if_someone_is_here() {
  (( $(idle_seconds) + 1 >= SECONDS - STARTED )) && return 0
  INTERRUPTED=1
  bad "idle Mac" "someone is using it; stopped"
  summary
}
cleanup() {
  if [[ -s "$JOURNAL" ]] && jq -es --arg id "$ID" 'last | .id == $id and .phase != "finished"' "$JOURNAL" >/dev/null 2>&1; then
    hear stop
    for _ in {1..20}; do
      [[ ! -e "$JOURNAL" ]] && break
      jq -es --arg id "$ID" 'last | .id == $id and .phase == "finished"' "$JOURNAL" >/dev/null 2>&1 && break
      sleep 0.1
    done
  fi
  # A failed removal check can leave a finished test record behind.
  if [[ -s "$JOURNAL" ]] && jq -es --arg id "$ID" 'all(.[]; .id == $id) and (last | .phase == "finished")' "$JOURNAL" >/dev/null 2>&1; then
    rm -f "$JOURNAL"
  fi
  if (( OPENED_SETTINGS )) && pgrep -x 'System Settings' >/dev/null; then
    osascript -e 'tell application id "com.apple.systempreferences" to quit' >/dev/null 2>&1
  fi
  if (( ! INTERRUPTED )) && [[ -n "$FRONT" && "$FRONT" != "$(front_id)" ]]; then open -b "$FRONT"; fi
  rm -rf "$WORK"
}
trap cleanup EXIT
trap 'INTERRUPTED=1; bad "walkthrough" "interrupted"; summary' INT TERM

cat > "$POST" <<'JS'
function run(argv) {
  ObjC.import("Foundation")
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    argv[0], $(), $(JSON.parse(argv[1])), true)
}
JS

# The control hook accepts a job, but the helper only posts the action, JSON and output path. Add the job to
# that notification while keeping the helper's result handling. Step events for this job cannot start a chat turn.
control() {
  stop_if_someone_is_here
  R=$(ZEN_TEST_JOB="$JOB" ZEN_TEST_POST="$POST" zsh -c '
    osascript() {
      [[ $# == 6 && "$1" == -l && "$2" == JavaScript && "$3" == -e ]] || return 1
      local info
      info=$(jq -nc --arg job "$ZEN_TEST_JOB" --arg json "$5" --arg out "$6" \
        '\''{action:"control", $job, $json, $out}'\'') || return 1
      /usr/bin/osascript -l JavaScript "$ZEN_TEST_POST" com.pixelzen.app.action "$info" >/dev/null
    }
    source Scripts/control-test.sh "$@"
  ' walkthrough-control "$1" "$WORK/result.txt" 2>&1) || true
  stop_if_someone_is_here
  [[ "$R" == 'OK in '* ]]
}
mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
since() { tail -n +"$((START + 1))" "$LOG"; }
# Zen may say something as a ring ends ("All 3 steps done", "That's gone"): idle starts once it's quiet again and
# other apps' sound is back.
settle() {
  local last
  for _ in {1..150}; do
    last=$(since | grep "state: " | tail -1)
    [[ -z "$last" || "$last" == *"-> idle" ]] && break
    sleep 0.1
  done
  if since | grep -q "ducking: other audio lowered"; then
    for _ in {1..80}; do since | grep -qE "ducking: other audio (restored|back with)" && break; sleep 0.1; done
  fi
  sleep 1
}
await() {
  local tries=$(( ${2:-5} * 10 ))
  for _ in $(seq $tries); do
    stop_if_someone_is_here
    [[ -n "$(since | grep -F -- "$1")" ]] && return 0
    sleep 0.1
  done
  return 1
}
guide_log() { since | grep -F 'guide: ' | tail -3; }
step_log() { await "guide: walkthrough step $1 of 3"; }
journal_at() {
  jq -es --arg id "$ID" --argjson index "$1" --arg phase "$2" 'last | .id == $id and .index == $index and .phase == $phase' \
    "$JOURNAL" >/dev/null 2>&1
}
number_of() {  # $1 listing, $2 label: the [n] of the first visible line that quotes the label
  printf '%s\n' "$1" | awk -v want="\"$2\"" 'index($0, want) && /^\[[0-9]+\]/ && !/\(out of view\)$/ { sub(/^\[/, ""); sub(/\].*/, ""); print; exit }'
}
point() {
  local n
  control '{"name":"ui_elements","app":"System Settings"}' || return 1
  n=$(number_of "$R" "$2")
  [[ -n "$n" ]] || { R="no visible '$2' row in ui_elements"; return 1; }
  mark
  control "$(jq -nc --arg id "$ID" --argjson n "$n" --argjson index "$1" --arg caption "$2" \
    '{name:"point_at",element:$n,$caption,step:{$index,total:3},walkthroughID:$id}')" &&
    [[ "$R" == *"Pointing at \"$2\""* ]] && await "guide: point element $n \"$2\"" 3
}
ring_frame() {
  rm -f "$WORK/frame"; zen ringFrame "\"out\": \"$WORK/frame\""
  for _ in {1..30}; do [[ -s "$WORK/frame" ]] && break; sleep 0.1; done
  cat "$WORK/frame" 2>/dev/null
}
about_center() {  # the ring panel also contains its caption, so use the AX row's center
  rm -f "$WORK/tree"
  zen axTree "\"app\": \"System Settings\", \"out\": \"$WORK/tree\", \"limit\": \"1000\""
  for _ in {1..30}; do [[ -s "$WORK/tree" ]] && break; sleep 0.1; done
  awk -v px="$1" -v py="$2" -v pw="$3" -v ph="$4" '
    BEGIN { want = "\"About\" @" }
    index($0, want) && !/ hidden / {
      split(substr($0, index($0, want) + length(want)), f, /[, x]/)
      x = f[1]; y = f[2]; w = f[3]; h = f[4]
      if (w > 0 && h > 0 && x >= px && y >= py && x+w <= px+pw && y+h <= py+ph) {
        print x+w/2, y+h/2; exit
      }
    }' "$WORK/tree" 2>/dev/null
}
click_at() {
  swift_e 'import AppKit
import CoreGraphics
guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences",
      let x = Double(CommandLine.arguments.suffix(2).first ?? ""),
      let y = Double(CommandLine.arguments.last ?? "") else { exit(1) }
let p = CGPoint(x: x, y: y)
for t in [CGEventType.leftMouseDown, .leftMouseUp] {
  CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}' -- "$@"
}
say_step() {
  stop_if_someone_is_here
  mark
  hear "$1" && await "guide: walkthrough command \"$1\"" 3 && step_log "$2"
}

for _ in {1..60}; do (( $(idle_seconds) >= 10 )) && break; sleep 1; done
(( $(idle_seconds) >= 10 )) || { bad "idle Mac" "try again when it's idle"; summary; }
STARTED=$SECONDS
[[ ! -e "$JOURNAL" ]] || { bad "journal" "a walkthrough journal already exists"; summary; }
[[ -r "$LOG" ]] || { bad "log" "cannot read $LOG"; summary; }
FRONT=$(front_id)
pgrep -x 'System Settings' >/dev/null || OPENED_SETTINGS=1

# General → About, then two other rows in General.
mark
if control '{"name":"open_settings_pane","pane":"General"}' && await 'guide: settings pane General' 6 &&
   control '{"name":"ui_elements","app":"System Settings"}' && [[ -n "$(number_of "$R" About)" ]]; then
  ok "settings pane (General contains About)"
else
  bad "settings pane" "${R:0:200}"; summary
fi
mark
if control "$(jq -nc --arg id "$ID" '{name:"guide_steps",walkthroughID:$id,steps:[
  {caption:"About",say:"Click About."},
  {caption:"Software Update",say:"Find Software Update."},
  {caption:"Storage",say:"Find Storage."}
]}')" && [[ "$R" == *'Walkthrough ready. Re-read the screen and point at step 1 of 3.'* ]] && step_log 1; then
  ok "plan accepted (step 1 of 3)"
else
  bad "plan accepted" "${R:0:200}"; summary
fi
if point 1 About && await 'guide: ring shown' 3; then
  read -r PX PY PW PH <<< "$(ring_frame)"
  if [[ -n "${PH:-}" && "$PX" != none ]]; then
    read -r CX CY <<< "$(about_center "$PX" "$PY" "$PW" "$PH")"
  fi
fi
if [[ -n "${CY:-}" ]]; then ok "step 1 ring (panel contains About at $CX,$CY)"
else bad "step 1 ring" "${R:0:200} $(guide_log)"; summary
fi

stop_if_someone_is_here
mark
if click_at "$CX" "$CY"; then
  STARTED=$SECONDS  # the scripted HID click can reset HIDIdleTime
  if await 'guide: ring ended (clicked)' 3 && step_log 2; then
    ok "click advances (inside About → step 2)"
  else
    bad "click advances" "$(guide_log)"; summary
  fi
else
  bad "click advances" "could not click About in front"; summary
fi
if jq -es --arg id "$ID" 'any(.[]; .id == $id and .phase == "running" and .index == 1) and
  (last | .id == $id and .phase == "running" and .index == 2 and .steps[0].status == "done")' "$JOURNAL" >/dev/null 2>&1; then
  ok "journal (saved plan and completed step 1)"
else
  bad "journal" "missing this plan's running step 1 and completed-step record"
fi

if ! control '{"name":"open_settings_pane","pane":"General"}' || ! point 2 'Software Update'; then
  bad "step 2 target" "${R:0:200}"; summary
fi
if say_step next 3; then ok "next (step 2 → step 3)"
else bad "next" "$(guide_log)"; summary
fi
if ! point 3 Storage; then bad "step 3 target" "${R:0:200}"; summary; fi
if say_step back 2; then ok "back (step 3 → step 2)"
else bad "back" "$(guide_log)"; summary
fi

if ! point 2 'Software Update'; then bad "detour target" "${R:0:200}"; summary; fi
stop_if_someone_is_here
mark
open -a Finder
for _ in {1..11}; do sleep 1; stop_if_someone_is_here; done
if [[ "$(front_id)" == com.apple.finder ]] && await 'guide: walkthrough paused at step 2' 3 && journal_at 2 paused; then
  ok "detour (Finder for 11 s; paused at step 2)"
else
  bad "detour" "$(guide_log)"; summary
fi
mark
open -b "$SETTINGS"
if step_log 2 && journal_at 2 running; then ok "resume (back in Settings at step 2)"
else bad "resume" "$(guide_log)"; summary
fi

if ! point 2 'Software Update' || ! say_step next 3 || ! point 3 Storage; then
  bad "finish" "could not reach the final target: ${R:0:160} $(guide_log)"; summary
fi
mark
stop_if_someone_is_here
if hear done && await 'guide: walkthrough finished (3 done, 0 skipped)' 3; then
  ok "finish (3 done, 0 skipped)"
else
  bad "finish" "$(guide_log)"; summary
fi
settle
# The finished card stays 3 s ("All 3 steps done"), and "Zen is using your screen" stays 10 s after the last screen
# action (each step's point_at): idle starts once both are gone.
sleep 11
SAMPLES=()
for _ in {1..5}; do
  stop_if_someone_is_here
  SAMPLES+=("$(ps -o %cpu= -p "$PID" | tr -d ' ')")
  sleep 1
done
C=$(printf '%s\n' "${SAMPLES[@]}" | awk '/^[0-9]+(\.[0-9]+)?$/ {sum += $1; count++} END {if (count == 5) printf "%.2f", sum/count}')
if [[ -n "$C" ]] && (( $(echo "$C < 0.5" | bc) )); then ok "idle after ($C%)"
else bad "idle after" "${C:-no CPU sample}% (limit 0.5%)"
fi
[[ ! -e "$JOURNAL" ]] && ok "journal removed" || bad "journal removed" "$JOURNAL still exists after finishing"
summary
