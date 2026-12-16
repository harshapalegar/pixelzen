#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
DMG="$ROOT/dist/PixelZen.dmg"
SITE_DOWNLOADS="$ROOT/site/downloads"
RELEASES_DIR="$ROOT/dist/releases"
SITE_CONFIG="$ROOT/site/config.js"
USE_EXISTING_DMG="${PIXELZEN_USE_EXISTING_DMG:-0}"

if [[ "$USE_EXISTING_DMG" != "1" ]]; then
  "$ROOT/Scripts/build-distributions.sh" "$CONFIG"
elif [[ ! -f "$DMG" ]]; then
  echo "error: PIXELZEN_USE_EXISTING_DMG=1 but dist/PixelZen.dmg does not exist" >&2
  exit 1
fi

mkdir -p "$SITE_DOWNLOADS" "$RELEASES_DIR"
cp "$DMG" "$SITE_DOWNLOADS/PixelZen.dmg"
cp "$DMG" "$RELEASES_DIR/PixelZen.dmg"

if [[ ! -f "$SITE_CONFIG" ]]; then
  cat > "$SITE_CONFIG" <<JS
window.PixelZenConfig = {
  downloadURL: "/downloads/PixelZen.dmg",
};
JS
fi

node --check "$ROOT/site/app.js" >/dev/null
node --check "$SITE_CONFIG" >/dev/null

echo "Prepared PixelZen.dmg in site/downloads and dist/releases, plus site/config.js"
