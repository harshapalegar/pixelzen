#!/bin/zsh
# Runs some of the Swift tests, with test.sh's Swift Testing flags, then deletes the ~425 MB Core ML cache each run
# leaves behind. Usage: Scripts/swift-test.sh 'RedactionTests|RingLayout'
set -uo pipefail
cd "$(dirname "$0")/.."
DEV=/Library/Developer/CommandLineTools/Library/Developer
FLAGS=()
[[ -d "$DEV/Frameworks/Testing.framework" ]] && FLAGS=(
  -Xswiftc -F -Xswiftc "$DEV/Frameworks" -Xlinker -F -Xlinker "$DEV/Frameworks"
  -Xlinker -rpath -Xlinker "$DEV/Frameworks" -Xlinker -rpath -Xlinker "$DEV/usr/lib"
  -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays
)
swift test "${FLAGS[@]}" --filter "${1:?a filter, e.g. RedactionTests}" 2>&1 | grep -E "✔|✘|error:|Test run" | grep -v '^ *|'
result=${pipestatus[1]}
rm -rf ~/Library/Caches/swiftpm-testing-helper/com.apple.e5rt.e5bundlecache
exit $result
