#!/bin/zsh
# Runs every automated test:
#   1. MountwellKit unit tests (core, sync engine, SigV4 vectors, WebDAV parsing).
#   2. Integration tests and the acceptance journeys through the sync engine, against local S3, WebDAV and
#      SFTP servers (script/test-servers.sh starts them; skipped with a note if they can't start).
#   3. The app's tests (design tokens' contrast, font, glyphs) in the Xcode project.
#   script/test.sh --quick   skips the servers and the 300 MB transfer tests
set -euo pipefail
ROOT="${0:A:h:h}"
run() { if [[ -x "$SLOT" ]]; then "$SLOT" Mountwell -- "$@"; else "$@"; fi; }
cd "$ROOT/Packages/MountwellKit"
if [[ "${1:-}" == "--quick" ]]; then
  run swift test --scratch-path "$HOME/Library/Developer/Xcode/DerivedData/Mountwell-spm" --skip "BackendIntegrationTests|EngineJourneyTests"
else
  "$ROOT/script/test-servers.sh" start || echo "Test servers didn't start; integration tests will be skipped."
  run swift test --scratch-path "$HOME/Library/Developer/Xcode/DerivedData/Mountwell-spm"
fi
cd "$ROOT"
command -v xcodegen >/dev/null && xcodegen generate --quiet
run xcodebuild -project Mountwell.xcodeproj -scheme Mountwell -configuration Debug \
  -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/Mountwell-local" -allowProvisioningUpdates \ test | grep -E "Test run|TEST (SUCCEEDED|FAILED)|✘"
