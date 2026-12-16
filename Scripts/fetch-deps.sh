#!/bin/zsh
# Fetches pinned third-party sources that are too heavy to clone (their git history runs to gigabytes), then applies
# PixelZen's changes to them (Scripts/patches; each patch says what it changes and why). A patch that no longer applies
# stops the build: after a version bump, check whether the change is still needed.
set -euo pipefail
cd "$(dirname "$0")/.."
FLUID=0.18.4
PATCHES=(Scripts/patches/fluidaudio-*.patch(N))
STAMP="$FLUID"
(( ${#PATCHES} )) && STAMP="$FLUID+$(cat $PATCHES | shasum | cut -c1-12)"
if [[ "$(cat .deps/FluidAudio/.pinned-version 2>/dev/null)" != "$STAMP" ]]; then
  echo "→ Fetching FluidAudio $FLUID"
  rm -rf .deps/FluidAudio "/tmp/FluidAudio-$FLUID"
  mkdir -p .deps
  curl -fsSL "https://codeload.github.com/FluidInference/FluidAudio/tar.gz/refs/tags/v$FLUID" | tar xz -C .deps
  mv ".deps/FluidAudio-$FLUID" .deps/FluidAudio
  for patch in $PATCHES; do
    echo "→ Applying $patch"
    patch --batch --forward --silent -p1 -d .deps/FluidAudio < "$patch"
  done
  echo "$STAMP" > .deps/FluidAudio/.pinned-version
fi
