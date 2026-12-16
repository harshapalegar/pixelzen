#!/bin/zsh
# The answer style (FOUNDATION-PLAN §11, TESTING.md §10), in the running PixelZen, with the AI: asked for once, it's
# kept in the memory both engines share and followed in a new conversation, on either engine. Requests go in through
# the dev hook `say` (as if said), in silent mode, so nothing is said out loud. French makes the style plain to see:
#
#   kept      on one engine, "From now on, please answer me in French." → the answer_style tool, and the style in
#             ~/.pixelzen/memory/answer-style.md
#   followed  a new conversation on that engine, then on the other: "Is the Pacific Ocean bigger than the Atlantic?"
#             and "Is a tomato a fruit?" are answered in French
#   back      on the other engine, "Answer in English again, the usual way." → the style is gone
#
# Uses the AI (two short requests on each engine) and leaves the test's short conversations in Threads. Your memory
# folder, silent mode and engine are put back afterwards, even when stopped, and Zen starts a new conversation.
# Waits until the Mac has been idle for 30 s and stops if someone uses it. Takes one to three minutes.
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch), and both Claude Code and Codex signed in.
# Usage: Scripts/answer-style-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
CONFIG="$HOME/.pixelzen/config.json"
MEMORY="$HOME/.pixelzen/memory"
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Dev hooks are off: defaults write com.pixelzen.app ZenDevHooks -bool true, then relaunch a local build."
  exit 1
}
WORK="$(mktemp -d -t zen-answer-style)"
POST="$WORK/post.js"
cat > "$POST" <<'JS'
function run(argv) {
  ObjC.import("Foundation")
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    argv[0], $(), $(JSON.parse(argv[1])), true)
}
JS
post() { osascript -l JavaScript "$POST" "$1" "$2" >/dev/null; }  # name, userInfo as JSON
quoted() { python3 -I -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$1"; }
hear() { post com.pixelzen.app.say "{\"text\": $(quoted "$1"), \"instant\": true}"; }  # as if said
zen() { post com.pixelzen.app.action "{\"action\": \"$1\"${2:+, $2}}"; }  # action, more of the userInfo
set_config() { zen setConfig "\"json\": $(quoted "$1")"; }

mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
mark
since() { tail -n +"$((START + 1))" "$LOG"; }
logged() { [[ -n "$(since | grep -F -- "$1")" ]]; }
await() {  # fixed text [seconds]: a log line since the mark
  local tries=$(( ${2:-5} * 10 ))
  for _ in $(seq $tries); do logged "$1" && return 0; sleep 0.1; done
  return 1
}
line() { since | grep -F -- "$1" | tail -1 | sed 's/^\[[^]]*\] //'; }
state() {  # what the dev hook `state` logs now: "state=idle task=idle … bar=hidden"
  local before=$START
  mark
  zen state
  await "dev state: " 3 && line "dev state: " | sed 's/^dev state: //'
  START=$before
}
reply() {  # the reply since the mark, waited for up to $1 seconds; empty when none came
  for _ in $(seq $(( $1 * 2 ))); do
    local found=$(since | grep -E '\] reply( \([^)]*\))?: ' | grep -vF '(handed to a task)' | tail -1)
    [[ -n "$found" ]] && { print -r -- "${found#*: }"; return 0; }
    sleep 0.5
  done
  return 1
}
is_french() {  # more French words than English ones, and a few of them
  python3 -I - "$1" <<'PY'
import re, sys
words = re.findall(r"[a-zàâçéèêëîïôûùüÿœ']+", sys.argv[1].lower())
fr = {"oui", "non", "le", "la", "les", "est", "plus", "que", "de", "des", "du", "un", "une", "et", "fruit", "océan",
      "grand", "pacifique", "atlantique", "d'accord", "c'est", "l'océan", "l'atlantique", "botaniquement", "tomate"}
en = {"the", "is", "yes", "no", "than", "bigger", "larger", "it", "a", "and", "of", "ocean", "tomato"}
f, e = sum(w in fr for w in words), sum(w in en for w in words)
sys.exit(0 if f >= 2 and f > e else 1)
PY
}
style_file() { [[ -f "$MEMORY/answer-style.md" ]] && cat "$MEMORY/answer-style.md"; }
await_style() {  # until the style file matches (1) or is gone (0), for up to 20 s
  for _ in {1..40}; do
    if (( $1 )); then
      style_file | grep -qiE 'french|fran[cç]ais' && return 0
    else
      style_file | grep -qiE 'french|fran[cç]ais' || return 0
    fi
    sleep 0.5
  done
  return 1
}

idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
wait_idle() {  # seconds of no key or click, waited for up to 10 minutes
  local said=0
  for _ in {1..120}; do
    (( $(idle_seconds) >= $1 )) && return 0
    (( said )) || print -r -- "  … waiting until the Mac has been idle for $1 s"
    said=1
    sleep 5
  done
  return 1
}
stop_if_someone_is_here() {
  (( $(idle_seconds) < SECONDS - STARTED )) || return 0
  echo "Someone is using the Mac: stopped"
  exit 1
}
settle() {  # Zen done with the last request: the follow-up mic closed, the island put away
  zen escape
  for _ in {1..30}; do
    [[ "$(state)" == "state=idle task=idle"* ]] && return 0
    sleep 0.5
  done
}

FAILED=0
ok() { print -r -- "  ✔ $1"; }
fail() { print -r -- "  ✘ $1"; FAILED=1; }

NOW=$(state)
[[ "$NOW" == "state=idle task=idle"*"tasks=0"*"paused=false"* ]] || {
  echo "Zen is busy or paused ($NOW): try again when it's free"
  rm -rf "$WORK"
  exit 1
}
read -r ENGINE SILENT <<< "$(python3 -I -c '
import json, sys
c = json.load(open(sys.argv[1]))
print(c.get("engine", "claude"), json.dumps(c.get("isSilentMode", False)))' "$CONFIG")"
OTHER=$([[ "$ENGINE" == "claude" ]] && echo chatgpt || echo claude)
mkdir -p "$MEMORY"
cp -Rp "$MEMORY" "$WORK/memory"
STARTED_MS=$(python3 -I -c 'import time; print(int(time.time() * 1000))')
restore() {
  zen escape
  set_config "{\"engine\": \"$ENGINE\", \"isSilentMode\": $SILENT}"
  rsync -a --delete "$WORK/memory/" "$MEMORY/"
  # What the test put in the Trash (the style it went back from): only files named as the brain names them, since it began.
  for file in "$HOME/.Trash/answer-style "<->.md(N); do
    local ms=${${file:t:r}#answer-style }
    (( ms >= STARTED_MS )) && rm -f "$file"
  done
  # The test's conversation isn't where your next request goes.
  (( TOUCHED )) && { sleep 2; zen newConversation; }
  rm -rf "$WORK"
}
TOUCHED=0
trap restore EXIT

wait_idle 30 || { echo "The Mac is in use: try again when it's free"; exit 1; }
STARTED=$SECONDS
set_config '{"isSilentMode": true}'
sleep 0.5

use() {  # engine: switch to it, wait for the brain, start a new conversation
  stop_if_someone_is_here
  local current=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1])).get("engine", "claude"))' "$CONFIG")
  if [[ "$current" != "$1" ]]; then
    mark
    set_config "{\"engine\": \"$1\"}"
    # The brain starts again on the other engine (only ChatGPT's start says which).
    await "brain: started" 20 || fail "switching to $1: $(since | tail -1 | sed 's/^\[[^]]*\] //')"
    sleep 3
  fi
  TOUCHED=1
  zen newConversation
  sleep 1.5
}
ask() {  # what to say, what the row is called: the reply, in French
  stop_if_someone_is_here
  mark
  hear "$1"
  local text
  if ! text=$(reply 90); then
    fail "$2: no reply in 90 s"
  elif is_french "$text"; then
    ok "$2: $text"
  else
    fail "$2, not in French: $text"
  fi
  settle
}

echo "→ Kept ($ENGINE)"
use "$ENGINE"
stop_if_someone_is_here
mark
hear "From now on, please answer me in French."
if TEXT=$(reply 90); then
  if await_style 1; then
    ok "saved: $(style_file | sed -n '/^---$/,/^---$/!p' | tr '\n' ' ' | sed 's/^ *//;s/ *$//')"
  else
    fail "the reply came ($TEXT) but no French style in $MEMORY/answer-style.md"
  fi
  STEPS=$(line "brain: steps: ")
  [[ "$STEPS" == *answer_style* ]] && ok "  with the answer_style tool ($STEPS)" || print -r -- "  · tools: ${STEPS:-none logged}"
  NEW=$(comm -13 <(ls "$WORK/memory") <(ls "$MEMORY") | grep -vx 'answer-style.md')
  [[ -z "$NEW" ]] && ok "  no other memory written" || fail "  other memories written: $NEW"
else
  fail "no reply in 90 s"
fi
settle

echo "→ Followed in a new conversation ($ENGINE)"
use "$ENGINE"
ask "Is the Pacific Ocean bigger than the Atlantic?" "the Pacific"

echo "→ Followed on the other engine ($OTHER)"
use "$OTHER"
ask "Is a tomato a fruit?" "a tomato"

echo "→ Back to the usual ($OTHER)"
stop_if_someone_is_here
mark
hear "Answer in English again, the usual way."
if TEXT=$(reply 90); then
  if await_style 0; then
    [[ -f "$MEMORY/answer-style.md" ]] && ok "the style no longer says French: $(style_file | tail -1)" \
      || ok "the style is gone ($TEXT)"
  else
    fail "the reply came ($TEXT) but the style still says French"
  fi
else
  fail "no reply in 90 s"
fi
settle

echo
(( FAILED )) && echo "✘ Some rows failed" || echo "✔ All rows passed"
exit $FAILED
