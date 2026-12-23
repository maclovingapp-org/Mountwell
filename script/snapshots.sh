#!/bin/zsh
# Renders Mountwell's screens with sample data (Debug build, fixture mode) and copies them to docs/design-review/.
#   script/snapshots.sh              # windows, panel, settings, editors: offscreen, needs no screen access
#   script/snapshots.sh --onboarding # also the onboarding pages (briefly makes a near-transparent window key)
#   Mountwell -MountwellSnapshots -MountwellOnboardingOffscreen YES  # onboarding fully offscreen, never key
set -euo pipefail
ROOT="${0:A:h:h}"
APP="$HOME/Library/Developer/Xcode/DerivedData/Mountwell-local/Build/Products/Debug/Mountwell.app"
OUT="$HOME/Library/Containers/com.macloving.mountwell/Data/tmp/MountwellSnapshots"
EXTRA=()
[[ "${1:-}" == "--onboarding" ]] && EXTRA=(-MountwellOnboardingSnapshots YES)
"$APP/Contents/MacOS/Mountwell" -MountwellSnapshots "${EXTRA[@]}"
mkdir -p "$ROOT/docs/design-review"
cp -R "$OUT"/ "$ROOT/docs/design-review/"
ls "$ROOT/docs/design-review"
