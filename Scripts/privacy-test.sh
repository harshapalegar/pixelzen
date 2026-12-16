#!/bin/zsh
# Screen privacy (SHOW-ME-PLAN §7), in the running PixelZen. Each row prints OK or what went wrong:
#
#   password field   a page in Safari with a password field holding a known value: Zen's screenshot logs
#                    "redacted 1 field", and has a black box the size of the field that the same page with a plain
#                    text field doesn't have
#   marks            the same with screenshot marks on
#   password app     with Keychain Access open in front, the screenshot logs its window as redacted
#   never read       read_text and ui_elements on Keychain Access are refused ("never to look at")
#
# Needs a local build (./build.sh) running with dev hooks on and Screen Recording + Accessibility granted to it.
# Opens Safari and Keychain Access, and closes them again. Takes about 30 seconds.
# Usage: Scripts/privacy-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
LOG="$HOME/.pixelzen/zen.log"
pgrep -x PixelZen >/dev/null || { echo "PixelZen isn't running"; exit 1; }
WORK="$(mktemp -d -t zen-privacy)"
FAILS=0
ok() { echo "OK    $1"; }
bad() { echo "FAIL  $1: $2"; FAILS=$((FAILS + 1)); }
mark() { START=$(wc -l < "$LOG" | tr -d ' '); }
since() { tail -n +"$((START + 1))" "$LOG"; }
control() { Scripts/control-test.sh "$1" "$WORK/result.txt" 2>&1; }
shot_path() {  # $1: a name. The screenshot just taken, copied aside (the next one is written to the same file)
  local shot; shot=$(grep -oE '/[^ ]+\.jpg' "$WORK/result.txt" | head -1)
  [[ -n "$shot" ]] || return 0
  # Named by the caller: $RANDOM repeats in each $(…) subshell, so two copies would share a name.
  cp "$shot" "$WORK/shot-$1.jpg" && print -r -- "$WORK/shot-$1.jpg"
}
black_pixels() {  # pure-ish black pixels in a JPEG
  python3 - "$1" <<'PY'
import sys, subprocess, tempfile, os, struct
out = tempfile.mktemp(suffix='.bmp')
subprocess.run(['sips', '-s', 'format', 'bmp', sys.argv[1], '--out', out], capture_output=True)
d = open(out, 'rb').read(); os.remove(out)
off = struct.unpack_from('<I', d, 10)[0]; w, h = struct.unpack_from('<ii', d, 18); bpp = struct.unpack_from('<H', d, 28)[0] // 8
row = (w * bpp + 3) & ~3
n = 0
for y in range(abs(h)):
    r = d[off + y * row: off + y * row + w * bpp]
    for x in range(0, w * bpp, bpp):
        if r[x] < 12 and r[x + 1] < 12 and r[x + 2] < 12: n += 1
print(n)
PY
}
page() {  # $1: input type
  cat > "$WORK/$1.html" <<HTML
<!doctype html><body style="margin:0;background:#ffe14d;font:40px -apple-system">
<div style="padding:120px"><label>Secret <input type="$1" value="hunter2hunter2" style="font:40px monospace;width:520px;height:70px;background:#ffe14d;border:4px solid #ffe14d"></label></div>
HTML
  open -a Safari "$WORK/$1.html"; sleep 2.5
  osascript -e 'tell application "Safari" to activate' >/dev/null; sleep 0.8
}

# password field: plain text first (the baseline), then the password field
page text
control '{"name":"screenshot"}' >/dev/null; BASE=$(shot_path base)
page password
mark
control '{"name":"screenshot"}' >/dev/null; SHOT=$(shot_path password)
if [[ -z "$SHOT" || -z "$BASE" ]]; then
  bad "password field" "no screenshot ($(head -c 200 "$WORK/result.txt"))"
else
  B0=$(black_pixels "$BASE"); B1=$(black_pixels "$SHOT")
  if since | grep -q "privacy: screenshot redacted 1 field" && (( B1 > B0 + 5000 )); then
    ok "password field (black pixels $B0 → $B1)"
  else
    bad "password field" "log: $(since | grep privacy: | tail -1); black pixels $B0 → $B1 ($SHOT)"
  fi
fi

# marks
mark
control '{"name":"screenshot","marks":true}' >/dev/null
since | grep -q "privacy: screenshot redacted 1 field" && ok "marks" || bad "marks" "no redaction logged with marks on"

# password app
open -a "Keychain Access"; sleep 2.5
osascript -e 'tell application "Keychain Access" to activate' >/dev/null 2>&1; sleep 0.8
mark
control '{"name":"screenshot"}' >/dev/null
# On macOS 26 Keychain Access first asks for Touch ID or the password: that prompt is what must be blacked out.
since | grep -qE "privacy: screenshot redacted .*(Keychain Access|a password prompt)" && ok "password app" \
  || bad "password app" "$(since | grep privacy: | tail -1)"

# never read
R1=$(control '{"name":"read_text","app":"Keychain Access"}')
R2=$(control '{"name":"ui_elements","app":"Keychain Access"}')
if [[ "$R1" == *"never to look at"* && "$R2" == *"never to look at"* ]]; then ok "never read"
else bad "never read" "read_text: ${R1:0:120} / ui_elements: ${R2:0:120}"
fi

osascript -e 'tell application "Keychain Access" to quit' >/dev/null 2>&1
osascript -e 'tell application "Safari" to close (every tab of front window whose URL contains "zen-privacy")' >/dev/null 2>&1
(( FAILS == 0 )) && echo "All privacy checks passed." || { echo "$FAILS failed."; exit 1; }
