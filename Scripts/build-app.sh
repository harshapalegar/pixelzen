#!/usr/bin/env bash
set -euo pipefail

# Builds PixelZen.app from the SwiftPM executable target and packages it into a
# launchable .app bundle. Uses whichever `swift` is on PATH (full Xcode or
# Command Line Tools). Adapted from the pixelzen-app-main reference pipeline.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-debug}"
SWIFT="${SWIFT:-$(command -v swift)}"
DEFAULT_IDENTITY="PixelZen Local Development"
SCRATCH_PATH="${PIXELZEN_SWIFT_SCRATCH_PATH:-$ROOT/.build}"
ENTITLEMENTS="$ROOT/PixelZen.entitlements"
SIGN_IDENTITY="${PIXELZEN_CODESIGN_IDENTITY:-}"
DEBUG_WITH_ENTITLEMENTS="${PIXELZEN_DEBUG_WITH_ENTITLEMENTS:-0}"
DEBUG_ENTITLEMENTS=""
BUNDLE_ID="${PIXELZEN_BUNDLE_ID:-com.pixelzen.local}"
BUNDLE_NAME="${PIXELZEN_BUNDLE_NAME:-Pixel Zen Local}"
BUNDLE_DISPLAY_NAME="${PIXELZEN_BUNDLE_DISPLAY_NAME:-$BUNDLE_NAME}"
URL_NAME="${PIXELZEN_URL_NAME:-$BUNDLE_ID}"
URL_SCHEME="${PIXELZEN_URL_SCHEME:-pixelzen-local}"

if [ "$CONFIG" = "release" ]; then
  if [ -z "$SIGN_IDENTITY" ]; then
    if [ "${PIXELZEN_SKIP_CODESIGN:-0}" = "1" ]; then
      echo "warning: release configuration but PIXELZEN_SKIP_CODESIGN=1, using ad-hoc signing." >&2
    else
      echo "error: release builds must be signed. Set PIXELZEN_CODESIGN_IDENTITY to a Developer ID Application certificate." >&2
      exit 1
    fi
  fi

  if [ -n "$SIGN_IDENTITY" ]; then
    IDENTITY_LINE="$(security find-identity -v -p codesigning 2>/dev/null | grep -F "$SIGN_IDENTITY" | head -n 1 || true)"
    if [[ "$IDENTITY_LINE" != *"Developer ID Application"* ]]; then
      if [ "${PIXELZEN_SKIP_CODESIGN:-0}" = "1" ]; then
        echo "warning: PIXELZEN_CODESIGN_IDENTITY does not match Developer ID Application, but PIXELZEN_SKIP_CODESIGN=1, using identity as-is." >&2
      else
        echo "error: PIXELZEN_CODESIGN_IDENTITY must match a Developer ID Application certificate in the macOS keychain." >&2
        exit 1
      fi
    fi
  fi
elif [ -z "$SIGN_IDENTITY" ] && security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$DEFAULT_IDENTITY\""; then
  SIGN_IDENTITY="$DEFAULT_IDENTITY"
  echo "note: using stable local signing identity '$DEFAULT_IDENTITY' for debug TCC permission persistence." >&2
fi

cd "$ROOT"

"$SWIFT" build --disable-sandbox -c "$CONFIG" --scratch-path "$SCRATCH_PATH" --product PixelZen
BUILD_DIR="$("$SWIFT" build --disable-sandbox -c "$CONFIG" --scratch-path "$SCRATCH_PATH" --show-bin-path)"

APP="${PIXELZEN_APP_PATH:-$ROOT/dist/PixelZen.app}"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
FRAMEWORKS="$CONTENTS/Frameworks"

rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES" "$FRAMEWORKS"

cp "$BUILD_DIR/PixelZen" "$MACOS/PixelZen"
chmod +x "$MACOS/PixelZen"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS/PixelZen" 2>/dev/null || true

# Info.plist (substitute the executable name placeholder and stamp the
# LaunchServices identity for the selected distribution).
sed 's/$(EXECUTABLE_NAME)/PixelZen/g' "$ROOT/Info.plist" > "$CONTENTS/Info.plist"
PLIST_BUDDY="/usr/libexec/PlistBuddy"
"$PLIST_BUDDY" -c "Set :CFBundleIdentifier $BUNDLE_ID" "$CONTENTS/Info.plist"
"$PLIST_BUDDY" -c "Set :CFBundleName $BUNDLE_NAME" "$CONTENTS/Info.plist"
"$PLIST_BUDDY" -c "Delete :CFBundleDisplayName" "$CONTENTS/Info.plist" >/dev/null 2>&1 || true
"$PLIST_BUDDY" -c "Add :CFBundleDisplayName string $BUNDLE_DISPLAY_NAME" "$CONTENTS/Info.plist"
"$PLIST_BUDDY" -c "Set :CFBundleURLTypes:0:CFBundleURLName $URL_NAME" "$CONTENTS/Info.plist"
"$PLIST_BUDDY" -c "Set :CFBundleURLTypes:0:CFBundleURLSchemes:0 $URL_SCHEME" "$CONTENTS/Info.plist"

# SwiftPM resource bundle (Assets.xcassets, etc.).
if [ -d "$BUILD_DIR/PixelZen_PixelZen.bundle" ]; then
  cp -R "$BUILD_DIR/PixelZen_PixelZen.bundle" "$RESOURCES/"
fi

# SwiftPM binary/dynamic frameworks (Sparkle, etc.).
find "$BUILD_DIR" -maxdepth 1 -name "*.framework" -type d -print0 | while IFS= read -r -d '' framework; do
  cp -R "$framework" "$FRAMEWORKS/"
done

# Runtime config: prefer an explicit config, then the real gitignored config,
# then the example Free config.
if [ -n "${PIXELZEN_CONFIG_PLIST:-}" ] && [ -f "$PIXELZEN_CONFIG_PLIST" ]; then
  cp "$PIXELZEN_CONFIG_PLIST" "$RESOURCES/Config.plist"
elif [ -f "$ROOT/PixelZen/Resources/Config.plist" ]; then
  cp "$ROOT/PixelZen/Resources/Config.plist" "$RESOURCES/Config.plist"
elif [ -f "$ROOT/PixelZen/Resources/Config.example.plist" ]; then
  echo "warning: no Config.plist found — bundling Config.example.plist with the Free distribution tier." >&2
  cp "$ROOT/PixelZen/Resources/Config.example.plist" "$RESOURCES/Config.plist"
fi



clean_app_xattrs() {
  find "$APP" -name ".DS_Store" -delete 2>/dev/null || true
  xattr -cr "$APP" 2>/dev/null || true
}
clean_app_xattrs

if [ "$CONFIG" != "release" ] && [ "$DEBUG_WITH_ENTITLEMENTS" != "1" ]; then
  DEBUG_ENTITLEMENTS="$(mktemp)"
  cat > "$DEBUG_ENTITLEMENTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.app-sandbox</key>
	<false/>
	<key>com.apple.security.network.client</key>
	<true/>
	<key>com.apple.security.files.user-selected.read-write</key>
	<true/>
	<key>com.apple.security.cs.disable-library-validation</key>
	<true/>
</dict>
</plist>
PLIST
fi

if [ -n "$SIGN_IDENTITY" ] && { [ "$CONFIG" = "release" ] || [ "$DEBUG_WITH_ENTITLEMENTS" = "1" ]; }; then
  codesign --force --deep --options runtime --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$APP" >/dev/null
elif [ -n "$SIGN_IDENTITY" ]; then
  codesign --force --deep --options runtime --entitlements "$DEBUG_ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$APP" >/dev/null
  rm -f "$DEBUG_ENTITLEMENTS"
  echo "note: PixelZen.app was signed with '$SIGN_IDENTITY' using local debug entitlements and without iCloud entitlements." >&2
elif [ "$CONFIG" = "release" ] && [ "${PIXELZEN_SKIP_CODESIGN:-0}" != "1" ]; then
  echo "error: release builds must be signed. Set PIXELZEN_CODESIGN_IDENTITY to a Developer ID Application certificate." >&2
  exit 1
elif [ "$CONFIG" != "release" ] && [ "$DEBUG_WITH_ENTITLEMENTS" != "1" ]; then
  codesign --force --deep --options runtime --entitlements "$DEBUG_ENTITLEMENTS" --sign - "$APP" >/dev/null 2>&1 || true
  rm -f "$DEBUG_ENTITLEMENTS"
  echo "warning: PixelZen.app was ad-hoc signed with local debug entitlements and without iCloud entitlements. macOS permissions may need to be re-granted after every rebuild. Create a '$DEFAULT_IDENTITY' codesigning certificate or set PIXELZEN_CODESIGN_IDENTITY for stable local TCC identity." >&2
else
  codesign --force --deep --options runtime --entitlements "$ENTITLEMENTS" --sign - "$APP" >/dev/null 2>&1 || true
  echo "note: PixelZen.app was ad-hoc signed ($CONFIG)." >&2
fi

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
[ -x "$LSREGISTER" ] && "$LSREGISTER" -f "$APP" >/dev/null 2>&1 || true

echo "$APP"
