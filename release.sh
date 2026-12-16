#!/bin/zsh
# Publishes an update to every PixelZen user. Builds the app, signs it, notarizes it, wraps it in a DMG, uploads
# the DMG to R2 (bucket zen-releases, served at $ZEN_DOWNLOAD_HOST), then publishes pixelzen.app/update.json, the
# feed every running copy of Zen checks every 6 hours and at launch. Each copy downloads the update, checks its
# SHA-256 and signature (same developer as the running app), and installs it in place once Zen has been quiet
# for two minutes (one for a critical fix).
#
# Two feeds (docs/zen/UPDATES.md, "Developer ID switch"):
#   update.json  read by 1.0.9 and later: every notarized release.
#   latest.json  read by copies up to 1.0.8, which accept only the local certificate: written only by --beta
#                releases, so it stays on the bridge release (1.0.9) that moves them onto update.json.
#
# Usage: ./release.sh <version> <build> ["release notes"] [--critical] [--beta] [--dry-run]
#   e.g. ./release.sh 1.0.11 132 "Clicks on the notch cards work again." --critical
#   --critical  installs after a minute of quiet, even where automatic updates are off
#   --beta      signs with the local identity and skips notarization. Publishes to latest.json, and to
#               update.json only until the first notarized release is live there.
#   --dry-run   builds, signs, notarizes, packages and writes the feeds under build/release-dry-run; uploads nothing
#
# Signing: the "Developer ID Application" identity in the keychain (or ZEN_SIGN_IDENTITY), notarized with the
# notarytool keychain profile "zen-notary" (or ZEN_NOTARY_PROFILE). One-time setup: docs/zen/UPDATES.md.
# Cloudflare: an R2 bucket "zen-releases" with public access on dl.pixelzen.app, the Pages project "pixelzen" for
# pixelzen.app, and `wrangler login` (or CLOUDFLARE_API_TOKEN).
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$PWD"

POSITIONAL=()
CRITICAL=false; BETA=0; DRY=0
for arg in "$@"; do
  case "$arg" in
    --critical) CRITICAL=true ;;
    --beta) BETA=1 ;;
    --dry-run) DRY=1 ;;
    *) POSITIONAL+=("$arg") ;;
  esac
done
VERSION="${POSITIONAL[1]:-}"
BUILD="${POSITIONAL[2]:-}"
NOTES="${POSITIONAL[3]:-}"
PROFILE="${ZEN_NOTARY_PROFILE:-zen-notary}"
BUCKET="${ZEN_RELEASE_BUCKET:-zen-releases}"
DOWNLOAD_HOST="${ZEN_DOWNLOAD_HOST:-https://dl.pixelzen.app}"
FEED_HOST="${ZEN_FEED_HOST:-https://pixelzen.app}"
FEED="$ROOT/site/public/update.json"
LEGACY_FEED="$ROOT/site/public/latest.json"
REDIRECTS="$ROOT/site/public/_redirects"
if command -v wrangler >/dev/null 2>&1; then WRANGLER=(wrangler); else WRANGLER=(npx --yes wrangler@4); fi

die() { echo "✘ $*" >&2; exit 1; }
[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || die "usage: ./release.sh <version x.y.z> <build> [notes] [--critical] [--beta]"
[[ "$BUILD" =~ '^[0-9]+$' ]] || die "build must be an integer"
# A universal build plus the DMG need room: a full disk failed a release halfway (DMG packaging).
FREE_KB="$(df -k "$ROOT" | tail -1 | awk '{print $4}')"
(( FREE_KB > 3000000 )) || die "only $(( FREE_KB / 1024 )) MB free: a release needs about 3 GB (clear build/, .build/ or caches)"
# A live feed's field (empty when there's no feed yet).
live() {
  { curl -sf "$FEED_HOST/$1?v=$RANDOM" || true; } \
    | FIELD="$2" bun -e 'try { console.log(JSON.parse(await Bun.stdin.text())[process.env.FIELD] ?? "") } catch { console.log("") }'
}
# The published build, on either feed: a release must be newer.
LIVE_BUILD="$(live update.json build)"; LEGACY_BUILD="$(live latest.json build)"
CURRENT_BUILD=$(( ${LIVE_BUILD:-0} > ${LEGACY_BUILD:-0} ? ${LIVE_BUILD:-0} : ${LEGACY_BUILD:-0} ))
(( BUILD > CURRENT_BUILD )) || die "build $BUILD must be above the published build $CURRENT_BUILD"

# Which feeds this release goes to (see the top of this file).
WRITE_FEED=1; WRITE_LEGACY=0
if (( BETA )); then
  unset ZEN_SIGN_IDENTITY
  export ZEN_LOCAL_SIGNING=1  # build.sh would otherwise pick the Developer ID in the keychain
  WRITE_LEGACY=1
  if [[ "$(live update.json notarized)" == true ]]; then
    WRITE_FEED=0
    echo "→ Beta: local identity, not notarized; published to latest.json only (copies up to 1.0.8)"
  else
    echo "→ Beta: local identity, not notarized (only updates copies signed with that identity)"
  fi
else
  if [[ -z "${ZEN_SIGN_IDENTITY:-}" ]]; then
    ZEN_SIGN_IDENTITY="$(security find-identity -v -p codesigning \
      | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -1)"
  fi
  [[ -n "$ZEN_SIGN_IDENTITY" ]] || die "no Developer ID Application certificate in the keychain (docs/zen/UPDATES.md), or pass --beta"
  export ZEN_SIGN_IDENTITY   # build.sh and package-dmg.sh sign with it
  security find-identity -p codesigning -v | grep -qF "$ZEN_SIGN_IDENTITY" || die "identity not in keychain"
  # The app trusts updates from Constants.developerTeamID: it must be the team that signs this build.
  TEAM="$(sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p' <<< "$ZEN_SIGN_IDENTITY")"
  grep -qF "developerTeamID = \"$TEAM\"" src/swift/app/constants.swift \
    || die "Constants.developerTeamID isn't $TEAM, the team of \"$ZEN_SIGN_IDENTITY\""
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
    || die "notarytool profile \"$PROFILE\" missing or rejected: xcrun notarytool store-credentials $PROFILE (docs/zen/UPDATES.md)"
  echo "→ Signing with $ZEN_SIGN_IDENTITY, notarizing with profile $PROFILE"
fi

DMG_NAME="PixelZen-$VERSION-$BUILD.dmg"   # unique per build: no edge cache can serve an older file under it
OUT="$ROOT/build"
if (( DRY )); then OUT="$ROOT/build/release-dry-run"; FEED="$OUT/update.json"; LEGACY_FEED="$OUT/latest.json"; fi
mkdir -p "$OUT"
DMG="$OUT/$DMG_NAME"
APP="$ROOT/build/PixelZen.app"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "→ Running the tests (a release never ships with a failing test)"
./test.sh > "$OUT/release-tests.log" 2>&1 || {
  grep -aE "✘|error:|error TS|signal| [1-9][0-9]* fail" "$OUT/release-tests.log" | tail -20 >&2
  die "tests failed: see $OUT/release-tests.log"
}
for d in "$ROOT/.build/"*-apple-macosx/debug(N); do rm -rf "$d"; done

ZEN_SHIPPING=1 ZEN_UNIVERSAL=1 ZEN_VERSION="$VERSION" ZEN_BUILD="$BUILD" ./build.sh
# Never ship the dev hooks (build.sh): any program on the Mac could drive Zen, and its permissions, through them.
if grep -aqF "dev hooks: on" "$APP/Contents/MacOS/PixelZen"; then die "the build has dev hooks in it"; fi

if (( ! BETA )); then
  echo "→ Notarizing PixelZen.app"
  ditto -c -k --keepParent "$APP" "$WORK/Zen.zip"
  xcrun notarytool submit "$WORK/Zen.zip" --keychain-profile "$PROFILE" --wait
  xcrun stapler staple "$APP"
  rm -f "$WORK/Zen.zip"
fi

echo "→ Building $DMG_NAME"
Scripts/package-dmg.sh "$APP" "$DMG" >/dev/null

if (( ! BETA )); then
  echo "→ Notarizing $DMG_NAME"
  xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose "$DMG"
fi

SHA256="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
URL="$DOWNLOAD_HOST/$DMG_NAME"

NOTARIZED=true; (( BETA )) && NOTARIZED=false
write_feed() {
  VERSION="$VERSION" BUILD="$BUILD" URL="$URL" SHA256="$SHA256" NOTES="$NOTES" CRITICAL="$CRITICAL" \
    NOTARIZED="$NOTARIZED" FEED="$1" bun -e '
const env = process.env
const feed = {
	version: env.VERSION,
	build: Number(env.BUILD),
	url: env.URL,
	sha256: env.SHA256,
	minimumSystemVersion: "14.0",
	critical: env.CRITICAL === "true",
	notarized: env.NOTARIZED === "true",
	releasedAt: new Date().toISOString(),
	notes: env.NOTES ?? "",
}
await Bun.write(env.FEED, JSON.stringify(feed, null, "\t") + "\n")
'
}
write_feeds() {
  (( WRITE_FEED )) && write_feed "$FEED"
  (( WRITE_LEGACY )) && write_feed "$LEGACY_FEED"
  return 0
}

if (( DRY )); then
  write_feeds
  echo "✓ Dry run: $DMG ($SHA256), feeds in $OUT. Nothing uploaded."
  exit 0
fi

echo "→ Uploading to R2 ($BUCKET/$DMG_NAME)"
"${WRANGLER[@]}" r2 object put "$BUCKET/$DMG_NAME" --file "$DMG" --content-type application/x-apple-diskimage \
  --remote >/dev/null
curl -sfL "$URL" -o "$WORK/check.dmg" || die "$URL isn't downloadable after upload (is the bucket public on $DOWNLOAD_HOST?)"
[[ "$(shasum -a 256 "$WORK/check.dmg" | cut -d' ' -f1)" == "$SHA256" ]] || die "$URL doesn't serve the uploaded DMG"

echo "→ Publishing the update feed"
write_feeds
# A feed this release doesn't write keeps its live contents (a deploy replaces every file, and a stale local copy
# must never move the copies that read it).
for NAME in update.json latest.json; do
  [[ "$NAME" == update.json ]] && (( WRITE_FEED )) && continue
  [[ "$NAME" == latest.json ]] && (( WRITE_LEGACY )) && continue
  curl -sf "$FEED_HOST/$NAME?v=$RANDOM" -o "$WORK/$NAME" && mv "$WORK/$NAME" "$ROOT/site/public/$NAME" || true
done
# Keep the site's other redirects and point /download (new buyers) at this release, if it's on update.json.
if (( WRITE_FEED )); then
  { grep -v '^/download ' "$REDIRECTS" 2>/dev/null || true; printf '/download %s 302\n' "$URL"; } > "$WORK/_redirects"
  mv "$WORK/_redirects" "$REDIRECTS"
fi
Scripts/deploy-site.sh
# A deploy takes a few seconds to reach every edge: wait for the feeds and /download to show this release.
for attempt in {1..24}; do
  FEED_OK=1; LEGACY_OK=1; DOWNLOAD_OK=1
  if (( WRITE_FEED )); then
    curl -sf "$FEED_HOST/update.json?v=$BUILD-$attempt" | grep -q "\"build\": $BUILD" || FEED_OK=0
    [[ "$(curl -s -o /dev/null -w '%{redirect_url}' "$FEED_HOST/download?v=$BUILD-$attempt")" == "$URL"* ]] || DOWNLOAD_OK=0
  fi
  if (( WRITE_LEGACY )); then
    curl -sf "$FEED_HOST/latest.json?v=$BUILD-$attempt" | grep -q "\"build\": $BUILD" || LEGACY_OK=0
  fi
  (( FEED_OK && LEGACY_OK && DOWNLOAD_OK )) && break
  sleep 5
done
(( FEED_OK )) || die "the live update.json doesn't show build $BUILD after 2 minutes"
(( LEGACY_OK )) || die "the live latest.json doesn't show build $BUILD after 2 minutes"
(( DOWNLOAD_OK )) || die "$FEED_HOST/download doesn't point at $URL after 2 minutes"

echo "✓ Released PixelZen $VERSION ($BUILD): $URL"
echo "  sha256 $SHA256"
echo "  Every running copy picks it up within 6 hours (at once on its next launch)."
echo "  Tag it: git tag v$VERSION && git push origin v$VERSION"
