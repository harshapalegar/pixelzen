#!/bin/zsh
# Builds PixelZen.app into ./build. Running it needs only Claude Code (the app's setup checks for it).
# Usage: ./build.sh [--install] [--run]
# Bun and Swift are needed to build only: the brain ships as a single compiled executable.
# Env: ZEN_VERSION / ZEN_BUILD (Info.plist versions; release.sh sets them), ZEN_SIGN_IDENTITY (a "Developer ID
# Application: …" identity: signs with the hardened runtime for notarization; without it, local signing),
# ZEN_UNIVERSAL=1 (arm64 + x86_64 app and brain, as release.sh builds; default: this Mac's architecture only).
set -euo pipefail
cd "$(dirname "$0")"
./Scripts/fetch-deps.sh
ROOT="$PWD"
APP="$ROOT/build/PixelZen.app"
BRAIN="$ROOT/build/brain"
VERSION="${ZEN_VERSION:-1.0.0}"
BUILD="${ZEN_BUILD:-1}"

echo "→ Installing brain dependencies"
bun install --frozen-lockfile --silent

ARCHS=("$(uname -m)")
[[ "${ZEN_UNIVERSAL:-0}" == 1 ]] && ARCHS=(arm64 x86_64)

echo "→ Compiling brain (single executable: ${ARCHS[*]})"
./node_modules/.bin/tsc --noEmit -p .
rm -rf "$BRAIN"; mkdir -p "$BRAIN"
SLICES=()
for ARCH in "${ARCHS[@]}"; do
  TARGET="bun-darwin-${ARCH/x86_64/x64}"
  bun build src/typescript/index.ts --compile --minify --target="$TARGET" --outfile "$BRAIN/zen-brain-$ARCH" >/dev/null
  SLICES+=("$BRAIN/zen-brain-$ARCH")
done
lipo -create "${SLICES[@]}" -output "$BRAIN/zen-brain"
rm -f "${SLICES[@]}"

echo "→ Compiling Swift (${ARCHS[*]})"
# One build per architecture (a multi-arch `swift build` needs full Xcode), merged with lipo. Fails on compile
# errors rather than packaging a previous build's binary.
# The dev hooks the test scripts drive the app through are compiled into local builds only. Any program can post
# them, so what ships (ZEN_SHIPPING=1, set by release.sh) leaves them out.
DEFINES=(-Xswiftc -DZEN_DEV_HOOKS)
[[ "${ZEN_SHIPPING:-0}" == 1 ]] && DEFINES=()
SLICES=()
for ARCH in "${ARCHS[@]}"; do
  TRIPLE=(--triple "$ARCH-apple-macosx14.0")
  if ! SWIFT_LOG="$(swift build -c release "${TRIPLE[@]}" "${DEFINES[@]}" 2>&1)"; then
    print -r -- "$SWIFT_LOG" | grep -E "error:" | sort -u
    echo "✘ Swift build failed ($ARCH)"
    exit 1
  fi
  ARCH_BIN="$(swift build -c release "${TRIPLE[@]}" "${DEFINES[@]}" --show-bin-path)/PixelZen"
  if [[ "${ZEN_SHIPPING:-0}" == 1 && "${ZEN_UNIVERSAL:-0}" == 1 ]]; then
    cp "$ARCH_BIN" "$ROOT/build/PixelZen-$ARCH"
    SLICES+=("$ROOT/build/PixelZen-$ARCH")
    rm -rf "$ROOT/.build/$ARCH-apple-macosx/release"
  else
    SLICES+=("$ARCH_BIN")
  fi
done
BIN="$ROOT/build/PixelZen"
lipo -create "${SLICES[@]}" -output "$BIN"
if [[ "${ZEN_SHIPPING:-0}" == 1 && "${ZEN_UNIVERSAL:-0}" == 1 ]]; then
  rm -f "${SLICES[@]}"
fi

echo "→ Rendering app icon"
ICONSET="$(mktemp -d)/zen.iconset"
swift assets/make-icon.swift "$ICONSET" light >/dev/null

echo "→ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/brain"
cp "$BIN" "$APP/Contents/MacOS/PixelZen"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/zen.icns"
rm -rf "${ICONSET:h}"  # mktemp left one of these behind per build
cp "$BRAIN/zen-brain" "$APP/Contents/Resources/brain/"
if [[ "${ZEN_SHIPPING:-0}" == 1 ]]; then
  rm -f "$BIN"
  rm -rf "$BRAIN"
fi
mkdir -p "$APP/Contents/Resources/Fonts"
cp Font/VT323-Regular.ttf Font/VT323-OFL.txt "$APP/Contents/Resources/Fonts/"
mkdir -p "$APP/Contents/Resources/Licenses"
cp LICENSE NOTICE COPYRIGHT TRADEMARKS.md third_party/BOL-LICENSE third_party/BUN-LICENSE.md \
  third_party/ACKNOWLEDGEMENTS.md Font/VT323-OFL.txt "$APP/Contents/Resources/Licenses/"
# The notices of what's linked into the binaries (FluidAudio and what it bundles; the brain's npm packages).
cp .deps/FluidAudio/LICENSE "$APP/Contents/Resources/Licenses/FluidAudio-LICENSE"
cp .deps/FluidAudio/ThirdPartyLicenses/NemoTextProcessing-LICENSE.md \
  .deps/FluidAudio/ThirdPartyLicenses/fastcluster-LICENSE.md "$APP/Contents/Resources/Licenses/"
cp node_modules/@anthropic-ai/claude-agent-sdk/LICENSE.md "$APP/Contents/Resources/Licenses/claude-agent-sdk-LICENSE.md"
cp node_modules/zod/LICENSE "$APP/Contents/Resources/Licenses/zod-LICENSE"
# What's new after an update comes from this (WhatsNew, FOUNDATION-PLAN §11): a release needs its entry first.
cp site/changelog.json "$APP/Contents/Resources/changelog.json"
if [[ "${ZEN_SHIPPING:-0}" == 1 ]] && ! grep -q "\"version\": \"$VERSION\"" site/changelog.json; then
  echo "⚠ site/changelog.json has no entry for $VERSION: this release shows no What's new card"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>PixelZen</string>
  <key>CFBundleDisplayName</key><string>PixelZen</string>
  <key>CFBundleIdentifier</key><string>com.pixelzen.app</string>
  <key>CFBundleExecutable</key><string>PixelZen</string>
  <key>CFBundleIconFile</key><string>zen</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>com.pixelzen.app.activate</string>
      <key>CFBundleURLSchemes</key><array><string>pixelzen</string></array>
    </dict>
  </array>
  <key>NSMicrophoneUsageDescription</key><string>Zen listens while you hold fn.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Zen reconnects your headphones when macOS hasn't switched their microphone on.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Zen shows your words live while you hold fn. Speech stays on this Mac.</string>
  <key>NSAudioCaptureUsageDescription</key><string>Zen turns other apps' sound down while you talk to it and while it speaks.</string>
  <key>NSAppleEventsUsageDescription</key><string>Zen controls other apps on your behalf when you ask it to.</string>
</dict>
</plist>
PLIST

# macOS ties privacy grants (mic, Accessibility, Screen Recording…) to the bundle id and signature. Local builds
# sign with the Developer ID in the keychain when there is one (hardened runtime, no timestamp, so offline and
# fast): to macOS this build and the installed app are then the same app, sharing one set of grants, so switching
# between them never asks again. ZEN_LOCAL_SIGNING=1 skips it. Without one: a stable self-signed identity, so
# grants survive rebuilds (ZEN_LOCAL_IDENTITY, default "PixelZen Local Development", or the older "PixelZen Local
# Signing" / "Bol Local Signing"), but macOS treats it as a different app from the installed one; else ad-hoc,
# a new app on every build. Nested executables are signed first, then the app.
TIMESTAMP=(--timestamp)
if [[ -z "${ZEN_SIGN_IDENTITY:-}" && "${ZEN_LOCAL_SIGNING:-0}" != 1 ]]; then
  ZEN_SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -nE 's/.*"(Developer ID Application: [^"]+)".*/\1/p' | head -1)"
  TIMESTAMP=(--timestamp=none)
fi
if [[ -n "${ZEN_SIGN_IDENTITY:-}" ]]; then
  echo "→ Signing with $ZEN_SIGN_IDENTITY (hardened runtime)"
  SIGN=(--force --sign "$ZEN_SIGN_IDENTITY" --options runtime "${TIMESTAMP[@]}")
  # Apple's timestamp server now and then answers nothing ("A timestamp was expected but was not found"): retry.
  sign() {
    for TRY in 1 2 3 4 5; do
      codesign "${SIGN[@]}" "$@" >/dev/null && return 0
      echo "  (signing failed, try $TRY of 5)"
      (( TRY < 5 )) && sleep $((TRY * 10))
    done
    return 1
  }
  sign --entitlements assets/entitlements/brain.entitlements "$APP/Contents/Resources/brain/zen-brain"
  sign --entitlements assets/entitlements/pixelzen.entitlements --identifier com.pixelzen.app "$APP"
  codesign --verify --deep --strict "$APP"
else
  IDENTITY=""
  for NAME in "${ZEN_LOCAL_IDENTITY:-PixelZen Local Development}" "PixelZen Local Signing" "Bol Local Signing"; do
    IDENTITY="$(security find-identity -p codesigning 2>/dev/null | awk -v n="\"$NAME\"" 'index($0, n) {print $2; exit}')"
    [[ -n "$IDENTITY" ]] && { echo "→ Signing with $NAME"; break; }
  done
  [[ -n "$IDENTITY" ]] || echo "→ Signing (ad-hoc; permissions may reset after rebuilds)"
  SIGN=(--force --sign "${IDENTITY:--}")
  codesign "${SIGN[@]}" "$APP/Contents/Resources/brain/zen-brain" >/dev/null
  codesign "${SIGN[@]}" --identifier com.pixelzen.app "$APP" >/dev/null
fi

DEST="$APP"
if [[ " $* " == *" --install "* ]]; then
  pkill -x PixelZen 2>/dev/null || true
  rm -rf "/Applications/PixelZen.app"
  cp -R "$APP" /Applications/
  DEST="/Applications/PixelZen.app"
  echo "→ Installed to $DEST"
fi
if [[ " $* " == *" --run "* ]]; then
  pkill -x PixelZen 2>/dev/null || true
  open "$DEST"
  echo "→ Launched"
fi
echo "✓ Done: $DEST ($(du -sh "$APP" | cut -f1))"
