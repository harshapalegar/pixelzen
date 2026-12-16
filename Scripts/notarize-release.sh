#!/usr/bin/env bash
set -euo pipefail

ARTIFACT="${1:-dist/PixelZen.dmg}"

if [ ! -f "$ARTIFACT" ]; then
  echo "error: artifact not found at $ARTIFACT" >&2
  exit 1
fi

if [ -n "${PIXELZEN_NOTARY_PROFILE:-}" ]; then
  xcrun notarytool submit "$ARTIFACT" \
    --keychain-profile "$PIXELZEN_NOTARY_PROFILE" \
    --wait
elif [ -n "${PIXELZEN_NOTARY_APPLE_ID:-}" ] && [ -n "${PIXELZEN_NOTARY_PASSWORD:-}" ] && [ -n "${PIXELZEN_NOTARY_TEAM_ID:-}" ]; then
  xcrun notarytool submit "$ARTIFACT" \
    --apple-id "$PIXELZEN_NOTARY_APPLE_ID" \
    --password "$PIXELZEN_NOTARY_PASSWORD" \
    --team-id "$PIXELZEN_NOTARY_TEAM_ID" \
    --wait
else
  echo "error: set PIXELZEN_NOTARY_PROFILE or PIXELZEN_NOTARY_APPLE_ID/PIXELZEN_NOTARY_PASSWORD/PIXELZEN_NOTARY_TEAM_ID" >&2
  exit 1
fi

xcrun stapler staple "$ARTIFACT"
spctl -a -vv -t open "$ARTIFACT"
