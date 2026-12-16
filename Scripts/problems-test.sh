#!/bin/zsh
# Checks the failures that explain themselves and Report a problem (docs/zen/FOUNDATION-PLAN.md §8), in the running
# PixelZen:
#   1. every card (dev hook `forceProblem`, each variant `problems` lists): it shows, and each of its buttons, pressed
#      (`pressCard`), does what it says (in rehearsal: it only logs which fix it would run);
#   2. what the engines answer, down the real path (`engineResult`): an outage, a dropped connection, a refusal, a limit
#      with its reset time, a sign-out, an error worded as a reply, and one Zen can't explain (no card: Report); and a
#      request sent while the engine's tool counts as not installed (`engineMissing`), on screen and out of sight;
#   3. the real disk check (`diskCheck`, "full" under 1 TB) and a screenshot refused for want of Screen Recording;
#   4. the click test on every card's every button (real clicks; skip with --no-clicks);
#   5. the report: written, private (0600 in a 0700 folder), with no words of yours unless ticked, your home folder as ~.
# Needs a local build (./build.sh) running with dev hooks on (`defaults write com.pixelzen.app ZenDevHooks -bool true`,
# then relaunch). Cards come up in the notch; the click test moves the pointer (it waits until the Mac is idle).
# Usage: Scripts/problems-test.sh [--no-clicks] [--mail]   (--mail also opens the report's draft in Mail)
set -uo pipefail
cd "$(dirname "$0")/.."
CLICKS=1; MAIL=0
for arg in "$@"; do
  case $arg in
    --no-clicks) CLICKS=0 ;;
    --mail) MAIL=1 ;;
  esac
done
LOG="$HOME/.pixelzen/zen.log"
WORK="${TMPDIR:-/tmp}/zen-problems-test"
mkdir -p "$WORK"
POST="$WORK/post.js"
cat > "$POST" <<'JS'
function run(argv) {
  ObjC.import("Foundation")
  const keys = [], values = []
  for (let i = 1; i + 1 < argv.length; i += 2) { keys.push($(argv[i])); values.push($(argv[i + 1])) }
  const info = $.NSDictionary.dictionaryWithObjectsForKeys($(values), $(keys))
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    argv[0], $(), info, true)
}
JS
post() { osascript -l JavaScript "$POST" "$@" >/dev/null; }
zen() { post com.pixelzen.app.action action "$@"; }

mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
since() { tail -n +"$((START + 1))" "$LOG"; }
logged() { [[ -n "$(since | grep -F -- "$1")" ]]; }
await() {  # fixed text [seconds]: a log line since the mark
  local tries=$(( ${2:-5} * 10 ))
  for _ in $(seq $tries); do logged "$1" && return 0; sleep 0.1; done
  return 1
}
line() { since | grep -F -- "$1" | tail -1 | sed 's/^\[[^]]*\] //'; }

FAILED=0
ok() { print -r -- "  ✔ $1"; }
fail() { print -r -- "  ✘ $1"; FAILED=1; }

idle_seconds() {
  osascript -l JavaScript -e 'ObjC.import("CoreGraphics")
    Math.floor(Math.min(...[10, 1, 3, 25].map((type) => $.CGEventSourceSecondsSinceLastEventType(1, type))))'
}
wait_idle() {
  local said=0
  while (( $(idle_seconds) < ${1:-3} )); do
    (( said )) || print -r -- "  … waiting until the Mac is idle"
    said=1
    sleep 1
  done
}

mark
zen problems
if ! await "dev problems: " 3; then
  echo "✘ No answer from PixelZen: it needs a local build running with dev hooks on."
  exit 1
fi
VARIANTS=(${=$(line "dev problems: " | sed 's/^dev problems: //')})
echo "→ 1. Every card, every button (${#VARIANTS} cards)"
# The buttons of a card, from its "problem: <variant> · <label> [<buttons>] (rehearsal)" line.
buttons_of() { sed -E 's/.*\[([^]]*)\] \(rehearsal\)$/\1/' <<< "$1"; }
for variant in $VARIANTS; do
  mark
  zen forceProblem name "$variant"
  if ! await "problem: $variant · " 3; then fail "$variant: no card"; continue; fi
  shown=$(line "problem: $variant · ")
  IFS=',' read -rA titles <<< "$(buttons_of "$shown")"
  pressed_all=1
  for i in {1..${#titles}}; do
    title="${titles[$i]# }"
    (( i > 1 )) && { mark; zen forceProblem name "$variant"; await "problem: $variant · " 3; }
    sleep 0.3
    mark
    zen pressCard button "$([[ $i == 1 ]] && echo primary || echo secondary)"
    if ! await "problem: $variant → $title (rehearsal)" 3; then
      fail "$variant: pressing $title did nothing ($(since | grep -E 'dev pressCard|problem:' | tail -1 | sed 's/^\[[^]]*\] //'))"
      pressed_all=0
    fi
  done
  (( pressed_all )) && ok "${shown#problem: }"
done

echo "→ 2. What the engines answer, down the real path"
await_re() {  # extended regex [seconds]
  local tries=$(( ${2:-5} * 10 ))
  for _ in $(seq $tries); do [[ -n "$(since | grep -E -- "$1")" ]] && return 0; sleep 0.1; done
  return 1
}
# text, error (1 or 0), the card's variants (a regex, or "none"), the button to press after ("esc" closes it), and
# what the card's line must hold.
real() {
  local text=$1 isError=$2 variants=$3 press=$4 expect=${5:-}
  sleep 0.5
  mark
  zen engineResult text "$text" error "$isError"
  if [[ $variants == none ]]; then
    if await "reply (error): " 3 && ! await "problem: " 1; then
      ok "an error Zen can't explain: no card, \"Didn't work out\" with Report"
    else
      fail "an error Zen can't explain: $(line 'problem: ')"
    fi
    zen escape
    return
  fi
  if ! await_re "problem: ($variants) · " 4; then
    fail "\"${text:0:60}\": no card ($(since | grep -E 'reply|problem' | tail -1 | sed 's/^\[[^]]*\] //'))"
    zen escape
    return
  fi
  local shown=$(since | grep -E "problem: ($variants) · " | tail -1 | sed 's/^\[[^]]*\] problem: //')
  if [[ -n $expect && $shown != *"$expect"* ]]; then fail "\"${text:0:60}\" → $shown: no \"$expect\""; else
    ok "\"${text:0:60}\" → $shown"
  fi
  if [[ $press == esc ]]; then zen escape; else mark; zen pressCard button "$press"; await "→ " 3; fi
  # A card with nothing more to press (the limit's own, with the other engine's offer off) closes with Esc.
  since | grep -q "dev pressCard: no such button" && zen escape
}
real "API Error: 529 Overloaded. This is a server-side issue, not your usage limit." 1 outage primary
real "API Error: Connection error." 1 unreachable primary
real "API Error: Claude Code is unable to respond to this request, which appears to violate our Usage Policy (https://www.anthropic.com/legal/aup)." 1 refused secondary
real "You've hit your session limit · resets 2:30pm" 1 "limit|limit/wait" secondary "Resets 2:30pm"
real "Not logged in · Please run /login" 1 signed-out esc
real "API Error: 529 Overloaded" 0 outage primary
real "Something odd happened that nobody planned for" 1 none esc
# An engine whose command-line tool isn't on this Mac (dev hook `engineMissing`: it counts as not installed, and the
# brain stops): what you ask meanwhile gets the card, and Zen is free again. The card was found out while the request
# was still being sent, so it used to be undone at once: "thinking" for good, or "On it" in its place. Nothing
# reaches an engine.
missing() {  # what's said, and where Zen works on it
  sleep 0.5
  mark
  post com.pixelzen.app.say text "$1"
  if ! await "problem: engine-missing · " 8; then
    fail "asked $2 without the engine's tool: no card ($(since | grep -E 'brain:|problem' | tail -1 | sed 's/^\[[^]]*\] //'))"
    zen escape
    return
  fi
  local shown=$(line "problem: engine-missing · " | sed 's/^problem: //')
  sleep 2  # past "On it" (1.4 s) and the 0.6 s a finished request lingers: neither may take the card away
  mark
  zen state
  await "dev state: " 3
  local state=$(line "dev state: ")
  if [[ $state == *"state=idle task=idle"* && $state == *"bar=moment"*"isn't installed"* ]]; then
    ok "asked $2 without the engine's tool → $shown; Zen is free, the card stays"
  else
    fail "asked $2 without the engine's tool → $shown, then: ${state#dev state: }"
  fi
  zen escape
}
mark
zen engineMissing on 1
if await "dev engineMissing: on" 3; then
  missing "Stay with me, count to three" "on screen"
  missing "Count to three" "out of sight"
else
  fail "no dev hook engineMissing (an older build?)"
fi
mark
zen engineMissing on 0
await "brain: started" 10 && ok "the brain started again" || fail "the brain didn't start again"

echo "→ 3. The disk check and a screenshot without Screen Recording"
mark
zen diskCheck gb 1000
if await "problem: disk-full · " 20; then
  ok "$(line 'dev diskCheck') → $(line 'problem: disk-full · ' | sed 's/^problem: //')"
  zen escape
else
  fail "the disk check showed no card ($(line 'dev diskCheck'))"
fi
sleep 0.5
mark
Scripts/control-test.sh '{"name":"screenshot"}' "$WORK/shot.txt" > /dev/null 2>&1
if grep -q "needs Screen Recording" "$WORK/shot.txt" 2>/dev/null; then
  if await "problem: screen-recording · " 5; then
    ok "a screenshot without Screen Recording → $(line 'problem: screen-recording · ' | sed 's/^problem: //')"
    zen escape
  elif logged "problem: screen-recording needed again"; then
    ok "a screenshot without Screen Recording: its card came less than 2 minutes ago, so not again"
  else
    fail "a screenshot without Screen Recording showed no card"
  fi
else
  ok "Screen Recording is on: a screenshot works ($(head -1 "$WORK/shot.txt" 2>/dev/null)), so no card to check"
fi

if (( CLICKS )); then
  echo "→ 4. The click test on every card's every button"
  wait_idle 3
  mark
  zen clickTest only problem
  if await "clicktest: done" 240; then
    results=$(line "clicktest: done" | sed 's/^clicktest: done · //' | perl -pe 's/ \xC2\xB7 /\n/g')
    total=$(grep -c . <<< "$results")
    bad=$(grep -v ": ok$" <<< "$results")
    if [[ -z "$bad" ]]; then ok "$total buttons clicked, all ok"; else fail "clicks: ${bad//$'\n'/; }"; fi
  else
    fail "the click test didn't finish"
  fi
fi

echo "→ 5. Report a problem"
report() {  # words (0/1) screenshot (0/1): the file it wrote, after its "report: written" line
  local words=$([[ $1 == 1 ]] && echo yes || echo no)
  mark
  zen report words "$1" screenshot "$2"
  await "; words $words; screenshot " 30 || return 1
  local file=$(line "; words $words; screenshot " | sed -E 's/^report: written (.*) \([0-9]+ lines;.*$/\1/')
  print -r -- "${file/#\~/$HOME}"
}
WORD_LINES='\] (heard \[|heard:|reply:|reply \(spoken|reply \(handed|task reply|early start|quick:|closer|barge-in:|pause read:|apple probe:)'
FILE=$(report 0 0)
if [[ -z "$FILE" || ! -f "$FILE" ]]; then
  fail "no report written"
else
  ok "written: ${FILE/#$HOME/~} ($(wc -l < "$FILE" | tr -d ' ') lines)"
  for part in "PixelZen problem report" "## This Mac" "## Zen" "## Timings" "## Recent errors" "## Recent log" "No audio"; do
    grep -qF -- "$part" "$FILE" || fail "the report has no \"$part\""
  done
  grep -q "^PixelZen [0-9]" "$FILE" && ok "$(grep -m1 '^PixelZen [0-9]' "$FILE") · $(grep -m1 '^macOS' "$FILE")" || fail "no versions"
  words=$(grep -cE "$WORD_LINES" "$FILE")
  (( words == 0 )) && ok "nothing you said or Zen replied" || fail "$words lines of your words in it"
  grep -q "/Users/" "$FILE" && fail "it names your home folder" || ok "your home folder is ~"
  grep -qE "clicktest:|dev (pressCard|forceProblem|engineResult|engineMissing|state)" "$FILE" && fail "the harnesses' lines are in it" \
    || ok "none of the harnesses' lines"
  [[ "$(stat -f %Lp "$FILE")" == 600 && "$(stat -f %Lp "$(dirname "$FILE")")" == 700 ]] \
    && ok "private: the file 600, its folder 700" || fail "not private: $(stat -f %Lp "$FILE") in $(stat -f %Lp "$(dirname "$FILE")")"
  grep -q "problem: outage" "$FILE" && ok "recent errors include this run's cards" || fail "this run's problem lines are missing"
fi
FILE=$(report 1 1)
if [[ -n "$FILE" && -f "$FILE" ]]; then
  words=$(grep -cE "$WORD_LINES" "$FILE")
  # The words the log holds from where the report's recent log begins: each must be in it.
  first=$(sed -n '/^## Recent log/{n;p;}' "$FILE" | grep -o '^\[[^]]*\]')
  had_words=$(awk -v from="$first" 'substr($0, 1, length(from)) >= from' "$LOG" | grep -cE "$WORD_LINES")
  if (( words < had_words )); then fail "ticked, but $words of $had_words lines of your words are in it"
  else ok "ticked: $words lines of your words ($had_words in the log over the same time)"; fi
  shot=$(line "report: written " | grep -o "screenshot [a-z]*")
  ok "with a screenshot asked for: $shot$([[ $shot == "screenshot no" ]] && echo " (no Screen Recording)")"
  grep -q "/Users/" "$FILE" && fail "ticked, it names your home folder" || ok "ticked, your home folder is still ~"
fi
if (( MAIL )); then
  mark
  zen report mail 1
  await "report: mail draft opened" 30 && ok "a Mail draft opened, the report attached" \
    || ok "$(line 'report: ')"
fi

echo
(( FAILED )) && echo "✘ Something failed" || echo "✔ All passed"
exit $FAILED
