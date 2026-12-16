#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELEASES_DIR="${1:-$ROOT/dist/releases}"
APPCAST_PATH="${2:-$ROOT/site/public/appcast.xml}"
SPARKLE_BIN="${SPARKLE_BIN:-}"
SPARKLE_ACCOUNT="${PIXELZEN_SPARKLE_ACCOUNT:-com.pixelzen.pro}"
DOWNLOAD_URL_PREFIX="${PIXELZEN_SPARKLE_DOWNLOAD_URL_PREFIX:-https://pixelzen.app/downloads/}"
PRODUCT_LINK="${PIXELZEN_SITE_URL:-https://pixelzen.app}"
PRIVATE_KEY_FILE="${PIXELZEN_SPARKLE_PRIVATE_KEY_FILE:-}"

if [ -z "$SPARKLE_BIN" ]; then
  for candidate in \
    "$ROOT/.build/artifacts/sparkle/Sparkle/bin/generate_appcast" \
    "$ROOT/.build/checkouts/Sparkle/bin/generate_appcast" \
    "/opt/homebrew/bin/generate_appcast"; do
    if [ -x "$candidate" ]; then
      SPARKLE_BIN="$candidate"
      break
    fi
  done
fi

if [ -z "$SPARKLE_BIN" ] || [ ! -x "$SPARKLE_BIN" ]; then
  echo "error: Sparkle generate_appcast not found. Set SPARKLE_BIN to Sparkle's generate_appcast executable." >&2
  exit 1
fi

if [ ! -d "$RELEASES_DIR" ]; then
  echo "error: releases directory not found at $RELEASES_DIR" >&2
  exit 1
fi

if ! find "$RELEASES_DIR" -maxdepth 1 -type f \( -name '*.dmg' -o -name '*.zip' -o -name '*.tar.*' \) | grep -q .; then
  echo "error: no release archives found in $RELEASES_DIR" >&2
  exit 1
fi

mkdir -p "$(dirname "$APPCAST_PATH")"
ARGS=(
  --account "$SPARKLE_ACCOUNT"
  --download-url-prefix "$DOWNLOAD_URL_PREFIX"
  --link "$PRODUCT_LINK"
  -o "$APPCAST_PATH"
)

if [ -n "$PRIVATE_KEY_FILE" ]; then
  ARGS+=(--ed-key-file "$PRIVATE_KEY_FILE")
fi

"$SPARKLE_BIN" "${ARGS[@]}" "$RELEASES_DIR"
echo "$APPCAST_PATH"
