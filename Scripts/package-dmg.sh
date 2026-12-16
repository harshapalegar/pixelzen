#!/bin/zsh
# Wraps PixelZen.app in the designed DMG (Paper board 12 · "Drag Zen home"): the sky background with pixel clouds,
# Zen's icon on the left, Applications on the right, and the footer ledge.
#
# Finder itself lays the window out (background, icon size and positions, no toolbar), through AppleScript, on a
# writable image that's then compressed. That's what recent Finder versions (macOS 15/26) honour; a background set
# by writing .DS_Store directly (dmgbuild) shows up grey there. Needs permission to control Finder (asked once).
#
# Usage: Scripts/package-dmg.sh [app] [out.dmg]      defaults: build/PixelZen.app → build/PixelZen.dmg
# Signs the DMG when ZEN_SIGN_IDENTITY is set (release.sh notarizes it afterwards).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/PixelZen.app}"
DMG="${2:-$ROOT/build/PixelZen.dmg}"
VOLUME="PixelZen"
BACKGROUND="$ROOT/assets/dmg/background.tiff"
# Window content size (background.html is 900 × 550) and where Finder puts the icons (centres, in points).
WIDTH=900
HEIGHT=550
ICON_SIZE=144
APP_AT="250, 258"
APPLICATIONS_AT="659, 258"

[[ -d "$APP" ]] || { echo "✘ $APP not found: run ./build.sh first" >&2; exit 1; }
[[ -f "$BACKGROUND" ]] || { echo "✘ $BACKGROUND missing: run assets/dmg/render-background.sh" >&2; exit 1; }

WORK="$(mktemp -d)"
MOUNT="$WORK/mount"
cleanup() {
  hdiutil detach "$MOUNT" -quiet -force 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

# 1. The disk's contents: the app, a link to Applications, the background in a hidden folder, the disk icon.
STAGE="$WORK/stage"
mkdir -p "$STAGE/.background"
# A clone, not a copy: on APFS it takes no room until changed (the app is about 190 MB, on disks that run full).
ditto --clone "$APP" "$STAGE/$(basename "$APP")"
ln -s /Applications "$STAGE/Applications"
cp "$BACKGROUND" "$STAGE/.background/background.tiff"
cp "$APP/Contents/Resources/zen.icns" "$STAGE/.VolumeIcon.icns"

# A disk from an earlier build still mounted under the same name would take the layout instead.
hdiutil detach "/Volumes/$VOLUME" -quiet -force 2>/dev/null || true

# 2. A writable image, mounted where Finder can see it.
SIZE_MB=$(( $(du -sm "$STAGE" | cut -f1) + 40 ))
hdiutil create -quiet -srcfolder "$STAGE" -volname "$VOLUME" -fs HFS+ -format UDRW -size "${SIZE_MB}m" "$WORK/rw.dmg"
mkdir -p "$MOUNT"
hdiutil attach "$WORK/rw.dmg" -readwrite -noverify -noautoopen -mountpoint "/Volumes/$VOLUME" -quiet
MOUNT="/Volumes/$VOLUME"
# The disk shows Zen's icon (the custom-icon flag on the volume root).
if command -v SetFile >/dev/null; then SetFile -a C "$MOUNT"; else
  xattr -wx com.apple.FinderInfo "0000000000000000040000000000000000000000000000000000000000000000" "$MOUNT"
fi

# 3. Finder lays out the window. The bounds include the title bar, so the content is exactly the background.
osascript <<OSA
tell application "Finder"
	tell disk "$VOLUME"
		open
		set current view of container window to icon view
		set toolbar visible of container window to false
		set statusbar visible of container window to false
		set pathbar visible of container window to false
		set sidebar width of container window to 0
		set the bounds of container window to {200, 120, 200 + $WIDTH, 120 + $HEIGHT + 28}
		set viewOptions to the icon view options of container window
		set arrangement of viewOptions to not arranged
		set icon size of viewOptions to $ICON_SIZE
		set text size of viewOptions to 13
		set label position of viewOptions to bottom
		set shows icon preview of viewOptions to false
		set background picture of viewOptions to file ".background:background.tiff"
		set position of item "$(basename "$APP")" of container window to {$APP_AT}
		set position of item "Applications" of container window to {$APPLICATIONS_AT}
		update without registering applications
		delay 1
		close
		open
		delay 1
		close
	end tell
end tell
OSA

# Finder writes .DS_Store a moment after closing the window.
for _ in {1..20}; do [[ -f "$MOUNT/.DS_Store" ]] && break; sleep 0.5; done
[[ -f "$MOUNT/.DS_Store" ]] || { echo "✘ Finder didn't save the window layout" >&2; exit 1; }
sync
hdiutil detach "$MOUNT" -quiet

# 4. Compressed, read-only, signed when there's an identity.
mkdir -p "$(dirname "$DMG")"
rm -f "$DMG"
hdiutil convert "$WORK/rw.dmg" -quiet -format UDZO -imagekey zlib-level=9 -o "$DMG"
if [[ -n "${ZEN_SIGN_IDENTITY:-}" ]]; then
  # Apple's timestamp server now and then answers nothing: retry.
  for TRY in 1 2 3 4 5; do
    codesign --force --sign "$ZEN_SIGN_IDENTITY" --timestamp "$DMG" && break
    (( TRY < 5 )) || exit 1
    echo "  (signing failed, try $TRY of 5)" >&2
    sleep $((TRY * 10))
  done
fi
echo "$DMG"
