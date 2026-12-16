#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLIST_BUDDY="/usr/libexec/PlistBuddy"

if [ "$#" -gt 0 ]; then
  APPS=("$@")
else
  APPS=("$ROOT/dist/PixelZen.app")
fi

print_plist_value() {
  local plist="$1"
  local key="$2"
  "$PLIST_BUDDY" -c "Print :$key" "$plist" 2>/dev/null || true
}

print_codesign_value() {
  local app="$1"
  local key="$2"
  codesign -dv --verbose=4 "$app" 2>&1 | awk -F= -v key="$key" '$1 == key { print substr($0, length(key) + 2); found=1 } END { if (!found) print "" }'
}

for app in "${APPS[@]}"; do
  if [ ! -d "$app" ]; then
    echo "app: $app"
    echo "  missing"
    continue
  fi

  plist="$app/Contents/Info.plist"
  executable_name="$(print_plist_value "$plist" "CFBundleExecutable")"
  executable_path="$app/Contents/MacOS/$executable_name"

  echo "app: $app"
  echo "  bundle_id: $(print_plist_value "$plist" "CFBundleIdentifier")"
  echo "  display_name: $(print_plist_value "$plist" "CFBundleDisplayName")"
  echo "  executable: $executable_path"
  echo "  codesign_identifier: $(print_codesign_value "$app" "Identifier")"
  echo "  signing_authority: $(print_codesign_value "$app" "Authority")"
  echo "  team_id: $(print_codesign_value "$app" "TeamIdentifier")"
  echo "  cdhash: $(print_codesign_value "$app" "CDHash")"
  echo "  signature: $(print_codesign_value "$app" "Signature")"
done
