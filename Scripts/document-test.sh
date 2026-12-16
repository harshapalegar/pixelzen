#!/bin/zsh
# read_document (SHOW-ME-PLAN §10), in the running PixelZen. Each row prints OK or what went wrong:
#
#   PDF              Preview's front PDF is named with its page count and three numbered sections
#   section          section 2 returns the second page's text, without the other pages
#   DOCX / HTML      TextEdit's front document is named and its two sections are in the answer
#   never look at    with TextEdit in front and temporarily on Never look at, reading it is refused
#   Finder selection a single selected .txt file is named and read without opening it
#   scanned PDF      Preview's image-only PDF is named and says `This PDF is a scan`
#
# Needs a running local build with dev hooks on, Accessibility for PixelZen and Terminal, Terminal Automation for
# Finder and System Events, swift, and jq. Waits for an idle Mac and stops if someone uses it. Closes its fixture windows.
# Usage: Scripts/document-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
CONFIG="$HOME/.pixelzen/config.json"
TEXTEDIT=com.apple.TextEdit
PREVIEW=com.apple.Preview
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
command -v jq >/dev/null || { echo "Needs jq (brew install jq)"; exit 1; }
[[ "$(defaults read com.pixelzen.app ZenDevHooks 2>/dev/null || echo 0)" == "1" ]] || {
  echo "Needs a local build running with ZenDevHooks on."
  exit 1
}
WORK=$(mktemp -d -t zen-document) || exit 1
# `swift -e CODE -- ARGS` reads ARGS as input files on this toolchain, so run CODE from a file instead.
swift_e() {
  local code="$1" file="$WORK/run-$RANDOM.swift"; shift; [[ "${1:-}" == -- ]] && shift
  printf '%s\n' "$code" > "$file" && swift "$file" "$@"
}
POST="$WORK/post.js"
PREFIX="ZenDocument-${WORK##*.}"
PDF="$PREFIX-report.pdf"
SCAN="$PREFIX-scan.pdf"
DOCX="$PREFIX-brief.docx"
HTML="$PREFIX-notes.html"
TXT="$PREFIX-selection.txt"
FAILS=0
PATCHED=0
OPENED_DOCS=0
FINDER_ID=""
FRONT=""
INTERRUPTED=0

ok() { echo "OK    $1"; }
bad() { echo "FAIL  $1: $2"; FAILS=$((FAILS + 1)); }
summary() { (( FAILS == 0 )) && echo "All document checks passed." || { echo "$FAILS failed."; exit 1; }; }
front_id() { lsappinfo info -only bundleid "$(lsappinfo front)" | sed -n 's/.*"CFBundleIdentifier"="\(.*\)".*/\1/p'; }
idle_seconds() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'; }
stop_if_someone_is_here() {
  (( $(idle_seconds) + 1 >= SECONDS - STARTED )) && return 0
  INTERRUPTED=1
  bad "idle Mac" "someone is using it; stopped"
  exit 1
}
never_look_at() { jq -c '.trust.neverLookAt // [] | arrays' "$CONFIG"; }
set_never_look_at() {
  local info
  info=$(jq -nc --argjson list "$1" '{action:"setConfig", json:({trust:{neverLookAt:$list}} | tojson)}') || return 1
  osascript -l JavaScript "$POST" com.pixelzen.app.action "$info" >/dev/null
}
wait_for_list() {
  for _ in {1..30}; do
    [[ "$(never_look_at 2>/dev/null)" == "$1" ]] && return 0
    sleep 0.1
  done
  return 1
}
restore_privacy() {
  (( PATCHED )) || return 0
  local current restored
  current=$(never_look_at) || return 1
  restored=$(jq -c --arg id "$TEXTEDIT" 'map(select(. != $id))' <<< "$current") || return 1
  set_never_look_at "$restored" && wait_for_list "$restored" || return 1
  PATCHED=0
}
cleanup() {
  restore_privacy || bad "restore privacy" "could not restore trust.neverLookAt"
  if (( OPENED_DOCS )); then
    osascript - "$PREFIX" >/dev/null <<'AS' || bad "close fixtures" "could not close Preview or TextEdit fixture windows"
on run argv
  set prefix to item 1 of argv
  tell application "System Events"
    repeat with appID in {"com.apple.Preview", "com.apple.TextEdit"}
      if exists (first application process whose bundle identifier is appID) then
        tell (first application process whose bundle identifier is appID)
          repeat (count of (windows whose name starts with prefix)) times
            set fixtureWindow to first window whose name starts with prefix
            click (first button of fixtureWindow whose subrole is "AXCloseButton")
          end repeat
        end tell
      end if
    end repeat
  end tell
end run
AS
  fi
  if [[ -n "$FINDER_ID" ]]; then
    osascript -e "tell application \"Finder\" to close Finder window id $FINDER_ID" >/dev/null ||
      bad "close fixtures" "could not close the Finder fixture window"
  fi
  if (( ! INTERRUPTED )) && [[ -n "$FRONT" && "$FRONT" != "$(front_id)" ]]; then open -b "$FRONT"; fi
  rm -rf "$WORK"
}
finish() { cleanup; trap - EXIT; summary; }
trap finish EXIT
trap 'INTERRUPTED=1; bad "document" "interrupted"; exit 1' INT TERM

cat > "$POST" <<'JS'
function run(argv) {
  ObjC.import("Foundation")
  $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
    argv[0], $(), $(JSON.parse(argv[1])), true)
}
JS

control() {
  stop_if_someone_is_here
  R=$(Scripts/control-test.sh "$1" "$WORK/result.txt" 2>&1) || true
  stop_if_someone_is_here
}
has_line() { grep -Fxq -- "$1" <<< "$R"; }
# The note's first line: "[Document: NAME, 3 pages]", with ` · path: "…"` before the bracket for files on disk.
has_header() {
  local line
  for line in "${(@f)R}"; do
    [[ "$line" == "[Document: $1]" || "$line" == "[Document: $1 · path: \""*'"]' ]] && return 0
  done
  return 1
}
opened_doc() {
  local app="$1" file="$2"
  stop_if_someone_is_here
  OPENED_DOCS=1
  open -b "$app" "$WORK/$file" || return 1
  for _ in {1..25}; do
    stop_if_someone_is_here
    if [[ "$(front_id)" == "$app" ]] && osascript -e "tell application \"System Events\" to get name of front window of (first application process whose bundle identifier is \"$app\")" 2>/dev/null |
       grep -Fq -- "${file%.*}"; then
      return 0
    fi
    sleep 0.2
  done
  return 1
}

# Selectable text in one PDF, and just a raster image in the other (see document-reader-tests.swift).
swift_e 'import CoreGraphics
import CoreText
import Foundation

let paths = CommandLine.arguments.suffix(2)
var page = CGRect(x: 0, y: 0, width: 612, height: 792)
let body = CGRect(x: 50, y: 50, width: 512, height: 692)
guard let report = CGContext(URL(fileURLWithPath: paths.first!) as CFURL, mediaBox: &page, nil),
      let scan = CGContext(URL(fileURLWithPath: paths.last!) as CFURL, mediaBox: &page, nil),
      let bitmap = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
else { exit(1) }
let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
let pages = ["Overview\nThe opening marker is copper.", "Findings\nThe middle marker is cobalt.",
    "Appendix\nThe closing marker is amber."]
for text in pages {
    let attributed = NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font])
    let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(attributed),
        CFRange(location: 0, length: attributed.length), CGPath(rect: body, transform: nil), nil)
    report.beginPDFPage(nil)
    CTFrameDraw(frame, report)
    report.endPDFPage()
}
report.closePDF()
bitmap.setFillColor(CGColor(gray: 0.8, alpha: 1))
bitmap.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
bitmap.setFillColor(CGColor(gray: 0.2, alpha: 1))
bitmap.fill(CGRect(x: 3, y: 10, width: 14, height: 2))
guard let image = bitmap.makeImage() else { exit(1) }
scan.beginPDFPage(nil)
scan.draw(image, in: body)
scan.endPDFPage()
scan.closePDF()
' -- "$WORK/$PDF" "$WORK/$SCAN" || { bad "fixtures" "could not create the two PDFs"; exit 1; }

cat > "$WORK/brief.txt" <<'TXT'
1. OVERVIEW
The document opens with a short briefing.

2. FINDINGS
The briefing marker is orchid.
TXT
textutil -convert docx -output "$WORK/$DOCX" "$WORK/brief.txt" || { bad "fixtures" "could not create the DOCX"; exit 1; }
cat > "$WORK/$HTML" <<'HTML'
<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>Document fixture</title></head><body>
<h1>Summary</h1><p>The summary starts here.</p>
<h2>Details</h2><p>The HTML marker is indigo.</p>
</body></html>
HTML
echo 'The Finder selection marker is saffron.' > "$WORK/$TXT"

for _ in {1..60}; do (( $(idle_seconds) >= 10 )) && break; sleep 1; done
(( $(idle_seconds) >= 10 )) || { bad "idle Mac" "try again when it's idle"; exit 1; }
STARTED=$SECONDS
FRONT=$(front_id)

if opened_doc "$PREVIEW" "$PDF"; then
  control '{"name":"read_document"}'
  if [[ "$R" == 'OK in '* ]] && has_header "$PDF, 3 pages" && has_line 'Outline:' &&
     [[ "$R" == *'Section 1: '* && "$R" == *'Section 2: '* && "$R" == *'Section 3: '* ]]; then
    ok "PDF ($PDF, 3 pages and an outline)"
  else
    bad "PDF" "${R:0:340}"
  fi
  control '{"name":"read_document","section":2}'
  if [[ "$R" == 'OK in '* && "$R" == *'Section 2 of 3: '* && "$R" != *'opening marker'* && "$R" != *'closing marker'* ]] &&
     has_header "$PDF, 3 pages" && has_line '[Page 2]' && has_line 'The middle marker is cobalt.'; then
    ok "section (page 2 only)"
  else
    bad "section" "${R:0:340}"
  fi
else
  bad "PDF" "Preview did not show $PDF"
  bad "section" "requires the fixture PDF in front"
fi

if opened_doc "$TEXTEDIT" "$DOCX"; then
  control '{"name":"read_document"}'
  if [[ "$R" == 'OK in '* ]] && has_header "$DOCX, 2 sections" && has_line 'Outline:' &&
     has_line 'Section 1: 1. OVERVIEW' && has_line 'Section 2: 2. FINDINGS' && has_line 'The briefing marker is orchid.'; then
    ok "DOCX ($DOCX, 2 sections)"
  else
    bad "DOCX" "${R:0:340}"
  fi

  # The config hook applies the same nested change as Settings. Put the original list back before continuing.
  stop_if_someone_is_here
  if ORIGINAL=$(never_look_at) && [[ -n "$ORIGINAL" ]]; then
    if ! jq -e --arg id "$TEXTEDIT" 'any(.[]; ascii_downcase == ($id | ascii_downcase))' <<< "$ORIGINAL" >/dev/null; then
      BLOCKED=$(jq -c --arg id "$TEXTEDIT" '. + [$id]' <<< "$ORIGINAL")
      PATCHED=1
      if ! set_never_look_at "$BLOCKED" || ! wait_for_list "$BLOCKED"; then
        bad "never look at" "setConfig did not add TextEdit to trust.neverLookAt"
        exit 1
      fi
    fi
    control '{"name":"read_document"}'
    if [[ "$R" == 'ERROR in '* ]] && has_line 'PixelZen is set never to look at TextEdit.'; then
      ok "never look at (TextEdit refused)"
    else
      bad "never look at" "${R:0:340}"
    fi
    restore_privacy || { bad "restore privacy" "could not restore trust.neverLookAt"; exit 1; }
  else
    bad "never look at" "cannot read trust.neverLookAt from $CONFIG"
  fi
else
  bad "DOCX" "TextEdit did not show $DOCX"
  bad "never look at" "requires the fixture DOCX in front"
fi

if opened_doc "$TEXTEDIT" "$HTML"; then
  control '{"name":"read_document"}'
  if [[ "$R" == 'OK in '* ]] && has_header "$HTML, 2 sections" && has_line 'Outline:' &&
     has_line 'Section 1: Summary' && has_line 'Section 2: Details' && has_line 'The HTML marker is indigo.'; then
    ok "HTML ($HTML, 2 sections)"
  else
    bad "HTML" "${R:0:340}"
  fi
else
  bad "HTML" "TextEdit did not show $HTML"
fi

stop_if_someone_is_here
FINDER_ID=$(osascript - "$WORK" <<'AS'
on run argv
  set fixtureFolder to (POSIX file (item 1 of argv)) as alias
  tell application "Finder"
    set fixtureWindow to make new Finder window to fixtureFolder
    return id of fixtureWindow
  end tell
end run
AS
)
if [[ "$FINDER_ID" =~ '^-?[0-9]+$' ]] && osascript - "$WORK/$TXT" >/dev/null <<'AS'
on run argv
  set fixtureFile to (POSIX file (item 1 of argv)) as alias
  tell application "Finder"
    activate
    reveal fixtureFile
    -- Finder takes a moment to report what reveal selected.
    set picked to {}
    repeat 20 times
      delay 0.1
      set picked to selection as alias list
      if (count of picked) is 1 then exit repeat
    end repeat
    if (count of picked) is not 1 then error "Expected just the fixture file to be selected"
    if (item 1 of picked) is not fixtureFile then error "Expected the fixture file to be selected"
  end tell
end run
AS
then
  for _ in {1..25}; do
    stop_if_someone_is_here
    [[ "$(front_id)" == com.apple.finder ]] && break
    sleep 0.2
  done
  if [[ "$(front_id)" == com.apple.finder ]]; then
    control '{"name":"read_document"}'
    if [[ "$R" == 'OK in '* ]] && has_header "$TXT" && has_line 'The Finder selection marker is saffron.'; then
      ok "Finder selection ($TXT read without opening it)"
    else
      bad "Finder selection" "${R:0:340}"
    fi
  else
    bad "Finder selection" "Finder did not come to the front"
  fi
else
  bad "Finder selection" "could not open the fixture window and select $TXT"
fi

if opened_doc "$PREVIEW" "$SCAN"; then
  control '{"name":"read_document"}'
  if [[ "$R" == 'OK in '* && "$R" != *'Section 1:'* ]] && has_header "$SCAN, 1 page" &&
     has_line 'This PDF is a scan; I can look at the pages instead'; then
    ok "scanned PDF (one image-only page, scan notice)"
  else
    bad "scanned PDF" "${R:0:340}"
  fi
else
  bad "scanned PDF" "Preview did not show $SCAN"
fi
