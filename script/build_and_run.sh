#!/bin/zsh
# Builds Syncline and launches the real .app bundle.
#
#   script/build_and_run.sh              Debug build, then launch
#   script/build_and_run.sh --release    Release build (arm64, Hardened Runtime), then launch
#   script/build_and_run.sh --build-only build without launching
#   script/build_and_run.sh --samples    Debug build with the sample folders (never your real tasks)
#
# DerivedData lives outside this folder: the SMB drive breaks code signing and the index store.
# Nothing here notarizes, uploads, tags or changes the version.
set -euo pipefail
ROOT="${0:A:h:h}"
CONFIG=Debug LAUNCH=1 EXTRA=()
for arg in "$@"; do
  case "$arg" in
    --release) CONFIG=Release ;;
    --build-only) LAUNCH=0 ;;
    --samples) EXTRA+=(--samples) ;;
    *) echo "Unknown option: $arg" >&2; exit 64 ;;
  esac
done
DERIVED="$HOME/Library/Developer/Xcode/DerivedData/Syncline-local"
cd "$ROOT"
command -v xcodegen >/dev/null && xcodegen generate --quiet
BUILD=(xcodebuild -project Syncline.xcodeproj -scheme Syncline -configuration "$CONFIG" -derivedDataPath "$DERIVED"
       -destination 'platform=macOS,arch=arm64' -allowProvisioningUpdates build)
if [[ -x "$SLOT" ]]; then "$SLOT" Syncline -- "${BUILD[@]}"; else "${BUILD[@]}"; fi
APP="$DERIVED/Build/Products/$CONFIG/Syncline.app"
echo "Built $APP"
if [[ $LAUNCH == 1 ]]; then
  pkill -x Syncline 2>/dev/null || true
  open -n "$APP" --args "${EXTRA[@]}"
fi
