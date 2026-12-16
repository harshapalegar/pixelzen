#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INFO_PLIST="${PIXELZEN_INFO_PLIST:-$ROOT/Info.plist}"
SPARKLE_ACCOUNT="${PIXELZEN_SPARKLE_ACCOUNT:-com.pixelzen.pro}"
GENERATE_KEYS="${SPARKLE_GENERATE_KEYS:-}"
PUBLIC_KEY="${PIXELZEN_SPARKLE_PUBLIC_KEY:-}"

if [[ ! -f "$INFO_PLIST" ]]; then
  echo "error: Info.plist not found at $INFO_PLIST" >&2
  exit 1
fi

if [[ -z "$PUBLIC_KEY" ]]; then
  if [[ -z "$GENERATE_KEYS" ]]; then
    for candidate in \
      "$ROOT/.build/artifacts/sparkle/Sparkle/bin/generate_keys" \
      "$ROOT/.build/checkouts/Sparkle/bin/generate_keys" \
      "/opt/homebrew/bin/generate_keys"; do
      if [[ -x "$candidate" ]]; then
        GENERATE_KEYS="$candidate"
        break
      fi
    done
  fi

  if [[ -z "$GENERATE_KEYS" || ! -x "$GENERATE_KEYS" ]]; then
    echo "error: Sparkle generate_keys not found. Build once or set SPARKLE_GENERATE_KEYS." >&2
    exit 1
  fi

  OUTPUT="$("$GENERATE_KEYS" --account "$SPARKLE_ACCOUNT")"
  PUBLIC_KEY="$(printf '%s\n' "$OUTPUT" | awk -F'[<>]' '/<string>/{print $3; exit}')"
fi

if [[ -z "$PUBLIC_KEY" || "$PUBLIC_KEY" == YOUR-* ]]; then
  echo "error: could not determine a usable Sparkle public key" >&2
  exit 1
fi

if /usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$INFO_PLIST" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $PUBLIC_KEY" "$INFO_PLIST"
else
  /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $PUBLIC_KEY" "$INFO_PLIST"
fi

echo "Configured SUPublicEDKey in $(realpath "$INFO_PLIST")"
echo "Sparkle signing account: $SPARKLE_ACCOUNT"
