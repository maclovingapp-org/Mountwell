#!/bin/zsh
# Builds Mountwell and launches the real app bundle.
#   script/build_and_run.sh             Debug
#   script/build_and_run.sh --release   Release
#   script/build_and_run.sh --fixtures  Debug with sample data (never touches your real connections)
# Builds go through the shared build slot when it exists (parallel Macloving sessions), and DerivedData stays
# off the SMB drive.
set -euo pipefail
ROOT="${0:A:h:h}"
CONFIG=Debug
ARGS=()
for arg in "$@"; do
  case "$arg" in
    --release) CONFIG=Release ;;
    --fixtures) ARGS=(-MountwellFixtures YES) ;;
  esac
done
DD="$HOME/Library/Developer/Xcode/DerivedData/Mountwell-local"
CMD=(xcodebuild -project "$ROOT/Mountwell.xcodeproj" -scheme Mountwell -configuration "$CONFIG" -derivedDataPath "$DD"
     -allowProvisioningUpdates build)
cd "$ROOT"
command -v xcodegen >/dev/null && xcodegen generate --quiet
if [[ -x "$SLOT" ]]; then "$SLOT" Mountwell -- "${CMD[@]}" | tail -3; else "${CMD[@]}" | tail -3; fi
APP="$DD/Build/Products/$CONFIG/Mountwell.app"
pkill -f "$APP/Contents/MacOS/Mountwell" 2>/dev/null || true
open -a "$APP" --args "${ARGS[@]}"
echo "Launched $APP"
