#!/usr/bin/env bash
set -euo pipefail

# Compiles and runs Scripts/checks/main.swift against Pixel Zen's pure-logic
# sources. Works with Command Line Tools only (no XCTest.framework required).
# For the canonical XCTest suite (Xcode/CI), run `swift test`.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SWIFTC="${SWIFTC:-$(command -v swiftc)}"
OUT="$(mktemp -d)/pixelzen-checks"

"$SWIFTC" -o "$OUT" \
  "$ROOT/Scripts/checks/main.swift" \
  "$ROOT"/PixelZen/Models/*.swift \
  "$ROOT/PixelZen/Engine/PlacementConvergence.swift" \
  "$ROOT/PixelZen/Engine/SpaceRebuildPlanner.swift" \
  "$ROOT/PixelZen/Engine/RestoreAttestor.swift" \
  "$ROOT/PixelZen/Engine/DocumentReopenPlanner.swift" \
  "$ROOT/PixelZen/Engine/SpaceIndexResolver.swift" \
  "$ROOT/PixelZen/Engine/WindowReadinessJudge.swift" \
  "$ROOT/PixelZen/Engine/RestoreBlueprint.swift" \
  "$ROOT/PixelZen/Managers/IgnoreListManager.swift" \
  "$ROOT/PixelZen/Managers/DisplayMatcher.swift" \
  "$ROOT/PixelZen/Managers/WorkspacePreferences.swift" \
  "$ROOT/PixelZen/Services/AppConfig.swift" \
  "$ROOT/PixelZen/Services/FileStorageService.swift"

"$OUT"
