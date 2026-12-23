#!/bin/zsh
# Sets up the acceptance journeys against local servers, without driving the screen:
# starts the test servers, launches the Debug build in the background with one connection of each kind,
# and prints where each connection appears (~/Library/CloudStorage/…). The journeys themselves are then run
# from the shell against those folders (docs/ACCEPTANCE.md lists the steps and results).
set -euo pipefail
ROOT="${0:A:h:h}"
APP="${MOUNTWELL_APP:-$HOME/Library/Developer/Xcode/DerivedData/Mountwell-local/Build/Products/Debug/Mountwell.app}"
"$ROOT/script/test-servers.sh" start >/dev/null
ENV="$("$ROOT/script/test-servers.sh" path)/env.json"
JSON=$(/usr/bin/env python3 -I - "$ENV" <<'PY'
import json, sys
e = json.load(open(sys.argv[1]))
key = open(e["sftp"]["keyFile"]).read()
host = open(e["sftp"]["hostKeyFile"]).read().strip()
base = {"port": None, "username": "", "remoteFolder": "", "bucket": "", "region": "us-east-1", "pathStyle": True,
        "sftpAuth": "password", "createdAt": 0}
out = [
  {"config": dict(base, id="0A000000-0000-4000-8000-0000000000A1", name="Local S3", kind="s3", address=e["s3"]["endpoint"],
                  username=e["s3"]["access"], bucket=e["s3"]["bucket"], remoteFolder="acceptance"),
   "secret": {"password": e["s3"]["secret"]}},
  {"config": dict(base, id="0A000000-0000-4000-8000-0000000000A2", name="Local WebDAV", kind="webdav", address=e["webdav"]["url"],
                  username=e["webdav"]["user"]), "secret": {"password": e["webdav"]["password"]}},
  {"config": dict(base, id="0A000000-0000-4000-8000-0000000000A3", name="Local SFTP", kind="sftp", address=e["sftp"]["host"],
                  port=e["sftp"]["port"], username=e["sftp"]["user"], remoteFolder=e["sftp"]["root"], sftpAuth="privateKey",
                  trustedHostKey=host), "secret": {"privateKey": key}},
]
for o in out:
    o["config"] = {k: v for k, v in o["config"].items() if v is not None}
print(json.dumps(out))
PY
)
# Onboarding is reviewed separately; don't open it during an unattended run.
defaults write "$HOME/Library/Containers/com.macloving.mountwell/Data/Library/Preferences/com.macloving.mountwell" MaclovingOnboardingShownVersion -int 1
"$APP/Contents/MacOS/Mountwell" -MountwellAddLocalServers "$JSON" > "${TMPDIR:-/tmp}/mountwell-acceptance.log" 2>&1 &
sleep 6
/usr/bin/fileproviderctl domain list 2>/dev/null | grep -i -A3 mountwell || true
ls -d "$HOME/Library/CloudStorage/"*Mountwell* 2>/dev/null || echo "No Mountwell folders in ~/Library/CloudStorage yet"
