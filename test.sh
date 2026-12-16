#!/bin/zsh
# Runs the Swift tests and the TypeScript checks. Works with just the Command Line Tools
# (which ship Swift Testing outside the default search paths).
set -euo pipefail
cd "$(dirname "$0")"
./Scripts/fetch-deps.sh
./node_modules/.bin/tsc --noEmit -p .
bun test ./src/typescript # ./: a path, not a filter that also picks up copies of the source under build/
bun test ./site/tests
if bun fmt --help >/dev/null 2>&1; then bun fmt --check .; else echo "→ bun fmt unavailable on this Bun; skipping TS format check"; fi
swift format lint --strict -r src/swift tests/swift
DEV=/Library/Developer/CommandLineTools/Library/Developer
FLAGS=()
[[ -d "$DEV/Frameworks/Testing.framework" ]] && FLAGS=(
  -Xswiftc -F -Xswiftc "$DEV/Frameworks" -Xlinker -F -Xlinker "$DEV/Frameworks"
  -Xlinker -rpath -Xlinker "$DEV/Frameworks" -Xlinker -rpath -Xlinker "$DEV/usr/lib"
  # CLT 26.x ships _Testing_Foundation without its Modules; skip the Foundation cross-import overlay.
  -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays
)
# One at a time: all 1,300 at once kept the Mac so busy that the tests of how long things take failed (about 85 s).
swift test --no-parallel "${FLAGS[@]}" 2>&1 | grep -E "✔|✘|error:|Test run"
