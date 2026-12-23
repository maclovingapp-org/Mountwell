# Permissions

Mountwell asks for nothing beyond what its job needs. Both processes are sandboxed and use the Hardened Runtime.
There are no privacy (TCC) permissions, no administrator rights, no helper tools, and no Full Disk Access.

| Capability | Mechanism | App | Extension | Why |
|---|---|---|---|---|
| App Sandbox | entitlement `com.apple.security.app-sandbox` | yes | yes | Required for File Provider extensions; the app is sandboxed too |
| Outgoing network connections | `com.apple.security.network.client` | yes | yes | Talking to the servers you add (the app checks the details; the extension syncs), and updates |
| Shared data | App Group `group.com.macloving.mountwell` | yes | yes | Connections, settings, per-connection database and status |
| Shared secrets | Keychain group `YOURTEAMID.com.macloving.mountwell.shared` | yes | yes | Passwords, S3 secret keys and SSH private keys, readable by the extension |
| A file you choose | `com.apple.security.files.user-selected.read-only` | yes | no | Reading an SSH private key you pick in the open panel (a copy goes to the Keychain) |
| Sparkle installer | `com.apple.security.temporary-exception.mach-lookup.global-name` for `com.macloving.mountwell-spks` / `-spki` | yes | no | Sparkle's installer services in a sandboxed app |
| Finder locations | File Provider domains (`NSFileProviderManager`) | adds them | serves them | The person turns them on in System Settings › General › Login Items & Extensions if macOS asks |
| Open at login | `SMAppService.mainApp` | off by default | | Settings › Open Mountwell at login |

Not used: notifications, Accessibility, Screen Recording, Input Monitoring, Full Disk Access, file access outside
the sandbox, incoming connections, Apple Events.

Logging: the unified log (`com.macloving.mountwell`, categories app, sync, transport, cache). No file contents,
document titles or keystrokes; file and folder names never go into logs.
