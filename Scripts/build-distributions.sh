#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-debug}"
SITE_URL="${PIXELZEN_SITE_URL:-https://pixelzen.app}"
DIST_DIR="$ROOT/dist"
TMP_DIR="$(mktemp -d)"

trap 'rm -rf "$TMP_DIR"' EXIT

write_config() {
  local path="$1"
  cat > "$path" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>PIXELZEN_SITE_URL</key>
	<string>$SITE_URL</string>
</dict>
</plist>
PLIST
}

build_distribution() {
  local bundle_id="com.pixelzen.local"
  local display_name="Pixel Zen"
  local url_scheme="pixelzen"
  local app_path="$DIST_DIR/PixelZen.app"
  local dmg_path="$DIST_DIR/PixelZen.dmg"
  local config_path="$TMP_DIR/Config.plist"

  write_config "$config_path"

  echo "Building PixelZen.app..."
  PIXELZEN_CONFIG_PLIST="$config_path" \
  PIXELZEN_APP_PATH="$app_path" \
  PIXELZEN_BUNDLE_ID="$bundle_id" \
  PIXELZEN_BUNDLE_NAME="$display_name" \
  PIXELZEN_BUNDLE_DISPLAY_NAME="$display_name" \
  PIXELZEN_URL_NAME="$bundle_id" \
  PIXELZEN_URL_SCHEME="$url_scheme" \
    "$ROOT/Scripts/build-app.sh" "$CONFIG" >/dev/null

  local actual_bundle_id
  local actual_display_name
  local actual_url_scheme
  actual_bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_path/Contents/Info.plist")"
  actual_display_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$app_path/Contents/Info.plist")"
  actual_url_scheme="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleURLTypes:0:CFBundleURLSchemes:0' "$app_path/Contents/Info.plist")"
  if [[ "$actual_bundle_id" != "$bundle_id" || "$actual_display_name" != "$display_name" || "$actual_url_scheme" != "$url_scheme" ]]; then
    echo "error: PixelZen.app identity verification failed." >&2
    echo "  bundle: expected $bundle_id, got $actual_bundle_id" >&2
    echo "  name: expected $display_name, got $actual_display_name" >&2
    echo "  scheme: expected $url_scheme, got $actual_url_scheme" >&2
    exit 1
  fi

  echo "Packaging PixelZen.dmg..."
  PIXELZEN_DMG_VOLUME_NAME="Pixel Zen" \
    "$ROOT/Scripts/package-dmg.sh" "$app_path" "$dmg_path" >/dev/null

  echo "$app_path"
  echo "$dmg_path"
}

mkdir -p "$DIST_DIR"
build_distribution
