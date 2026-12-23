# Working on Mountwell

## How it works

```
Mountwell.app (sandboxed, menu bar + Connections window)
 ├─ adds one File Provider domain per connection (NSFileProviderManager)
 ├─ saves connections in the App Group, secrets in the shared Keychain group
 └─ reads each connection's status board (App Group files + a Darwin notification)

MountwellFileProvider.appex (sandboxed, NSFileProviderReplicatedExtension, one instance per domain)
 └─ ExtensionContext → ConnectionEngine (MountwellCore)
                         ├─ ItemDatabase (SQLite: what was last seen, stable IDs, change log, upload sessions)
                         ├─ RefreshScheduler (bounded, coalesced folder listings)
                         ├─ StatusReporter (live status for the menu)
                         └─ RemoteStore (MountwellTransports): S3Store · WebDAVStore · SFTPStore
```

- **`Packages/MountwellKit`**, a Swift package with no interface code:
  - `MountwellCore`: the `RemoteStore` protocol, connection settings, the versioned connections file, the
    Keychain store, the SQLite item database, listing diffs, conflict names, cache planning, the refresh
    scheduler, the status board, and `ConnectionEngine`, which does everything the extension needs.
  - `MountwellTransports`: S3 (AWS Signature V4, ListObjectsV2, streamed and resumable multipart uploads),
    WebDAV (PROPFIND, atomic PUT-then-MOVE), SFTP (Citadel on SwiftNIO SSH, pipelined reads and writes,
    resumable temp-file uploads, trust-on-first-use host keys).
- **`Extension/`**: the File Provider glue: items, enumerators with sync anchors, fetch (and partial fetch for
  large files), create, modify, delete, the Keep Downloaded Finder actions, cache eviction.
- **`App/`**: the menu bar app: Connections window, editor, menu panel, Settings, onboarding, design system.

### Sync rules

- These backends have no change feed. Mountwell lists a folder when Finder shows it (coalesced, at most two
  listings at once, not more than every 15 seconds per folder) and, while the extension runs, re-checks folders
  opened in the last 30 minutes every few minutes (Settings › Checking for changes). Changes are computed by
  comparing the listing with the database.
- **An error is not an empty folder.** Only a listing that succeeded changes what Mountwell knows. When the
  server can't be reached, a folder seen before is shown from the database; one never seen fails with an error.
- Item IDs are Mountwell's own and survive renames and moves made through Mountwell. Renames on the server are
  recognised when the server gives a file ID (WebDAV `oc:fileid`) or the same version tag and size (S3 ETags,
  WebDAV ETags); otherwise they look like a delete and an add.
- A listing that started before Mountwell wrote an item can't remove or overwrite it.
- **Conflicts keep both.** When a file changed on this Mac and on the server, the server's version stays under
  the original name and this Mac's goes up as `Name (conflict from <Mac>, 2026-11-13 22.10).ext`. When both
  sides create the same name, the same happens. Deleting a file that changed on the server is refused, so the
  system restores it.
- Uploads are atomic where the backend allows: WebDAV and SFTP write a hidden temporary file and move it into
  place; S3 objects appear only when complete. S3 multipart uploads and SFTP temp files resume after an
  interruption. Nothing is read whole into memory.
- Finder metadata (`.DS_Store`, `._*`) is never uploaded.

## Build, run, test

```bash
script/build_and_run.sh              # Debug; --release for Release; --fixtures for sample data
script/test.sh                       # everything; --quick skips the local servers
script/test-servers.sh start         # local S3, WebDAV and SFTP servers for tests (127.0.0.1 only)
script/acceptance.sh                 # Debug app with one connection of each kind to those servers
script/snapshots.sh [--onboarding]   # screenshots with sample data into docs/design-review/
```

Always build with `-derivedDataPath ~/Library/Developer/Xcode/DerivedData/Mountwell-local`: this folder is on an
SMB drive, where an in-tree DerivedData breaks code signing. `project.yml` is the source of truth (XcodeGen);
the generated project is committed.

## Permissions

See `docs/Permissions.md`. In short: App Sandbox for both the app and the extension, outgoing network
connections (its job), an App Group and a Keychain group shared by the two, and read access to a file you
choose (an SSH private key). No privacy (TCC) permissions. The person turns Mountwell's Finder locations on in
System Settings › General › Login Items & Extensions › File Providers if macOS doesn't do it on its own.

## Data

| What | Where |
|---|---|
| Connections (no secrets) | `~/Library/Group Containers/group.com.macloving.mountwell/Library/Application Support/Mountwell/Connections.json` (versioned; a newer format is refused, a damaged one is set aside) |
| Settings | `…/Mountwell/Settings.json` |
| What was last seen, per connection | `…/Mountwell/Domains/<id>/Items.sqlite` |
| Live status, per connection | `…/Mountwell/Status/<id>.json` |
| Passwords, secret keys, private keys | Keychain, access group `YOURTEAMID.com.macloving.mountwell.shared` |
| Downloaded files | managed by macOS (`~/Library/CloudStorage/Mountwell-<name>`) |

Removing a connection removes its Finder location, its downloaded copies, its database, status and Keychain
item. Nothing on the server is touched. If files haven't finished uploading, Mountwell asks whether to keep them
in a folder on this Mac or discard them.

No telemetry or analytics. Mountwell talks only to the servers you add (and macloving.app for updates). Logs
use the unified log (`com.macloving.mountwell`), never contain file contents, and keep names private.

## Troubleshooting

- **A connection doesn't appear in Finder.** Open System Settings › General › Login Items & Extensions, find
  File Providers (or Mountwell), and turn Mountwell on. `fileproviderctl dump com.macloving.mountwell.fileprovider`
  shows `enabled: no` until then.
- **"Sign-in failed".** Edit the connection and check the details; Try Again lifts the system's back-off.
- **"Server identity changed"** (SFTP): the server's host key no longer matches the one trusted the first time.
  Check with the server's owner; editing the connection's address asks to trust the new key.
- **Debugging the extension**: `docs/FileProvider-notes.md`.

## Licences

`LICENSES.md`.
