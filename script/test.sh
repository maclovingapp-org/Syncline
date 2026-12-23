#!/bin/zsh
# Runs Syncline's tests: the engine's Swift Testing suites (real fixture folders, a disk image for the
# unplugged-disk journey), then a build of the app and agent so they compile without warnings.
#
#   script/test.sh            engine tests + app build
#   script/test.sh --core     engine tests only
#   SYNCLINE_PERF=1 script/test.sh --core   also the 200,000-file comparison benchmark
set -euo pipefail
ROOT="${0:A:h:h}"
DERIVED="$HOME/Library/Developer/Xcode/DerivedData/Syncline-local"
run() { if [[ -x "$SLOT" ]]; then "$SLOT" Syncline -- "$@"; else "$@"; fi }
cd "$ROOT/Packages/SynclineCore"
run swift test --scratch-path "$DERIVED/spm"
[[ "${1:-}" == "--core" ]] && exit 0
cd "$ROOT"
command -v xcodegen >/dev/null && xcodegen generate --quiet
run xcodebuild -project Syncline.xcodeproj -scheme Syncline -configuration Debug -derivedDataPath "$DERIVED" \
  -destination 'platform=macOS,arch=arm64' -allowProvisioningUpdates build 2>&1 | tee "$DERIVED/last-build.log" | grep -E "^\*\* BUILD|: warning:|: error:" | grep -v appintentsmetadataprocessor || true
grep -q "BUILD SUCCEEDED" "$DERIVED/last-build.log"
