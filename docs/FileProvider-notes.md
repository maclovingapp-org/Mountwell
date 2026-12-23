# File Provider notes

What was learned building Mountwell's extension on macOS 27.2 with Xcode 27.2 (SDK `MacOSX27.2.sdk`).

## Setup that works

- Extension point `com.apple.fileprovider-nonui`, principal class `$(PRODUCT_MODULE_NAME).FileProviderExtension`,
  `NSExtensionFileProviderDocumentGroup` = the App Group, `NSExtensionFileProviderSupportsEnumeration` = YES.
- Both targets sandboxed with the same App Group and Keychain group. Automatic signing creates the App IDs, the
  group and the development profiles (`xcodebuild … -allowProvisioningUpdates` with the team API key).
- The extension registers as soon as the app is launched from its build folder (no need to be in /Applications):
  `pluginkit -m -v -i com.macloving.mountwell.fileprovider` lists it.
- `NSFileProviderManager.add(domain)` creates `~/Library/CloudStorage/Mountwell-<display name>` at once.

## The switch only a person can turn on

A freshly added domain is **not enabled**. `fileproviderctl dump com.macloving.mountwell.fileprovider` shows
`enabled: no`, every operation is throttled with
`NSError: FP -2011 "Sync is not enabled"` (`domainDisabled`), and `ls` in the CloudStorage folder times out.
The person turns it on in System Settings › General › Login Items & Extensions (File Providers / Mountwell), or
from the prompt Finder shows. `NSFileProviderDomain.userEnabled` reflects it; Mountwell shows "Turned off in
Finder" with a button to that pane, and onboarding shows the live state.

## Useful commands

```bash
pluginkit -m -v -i com.macloving.mountwell.fileprovider          # is the extension registered?
fileproviderctl dump com.macloving.mountwell.fileprovider        # domains, enabled state, throttling, item states
fileproviderctl check -a ~/Library/CloudStorage/Mountwell-<name>  # consistency check of a domain
log stream --predicate 'subsystem == "com.macloving.mountwell"'  # Mountwell's own logs (app and extension)
log stream --process fileproviderd                               # the system side
ls -la ~/Library/CloudStorage/                                   # one folder per connection
```

`fileproviderctl` on this macOS has no domain enable/disable, materialize or evict commands (only dump,
diagnose, evaluate, check/repair, obfuscate). Reading a file in the CloudStorage folder from the shell downloads
it; writing uploads it, so shell commands exercise the extension end to end once the domain is enabled.

## Behaviour to remember

- The system calls `enumerateChanges` on the **working set** for replicated extensions. Folder enumerators
  return their items; their own change enumeration just reports the current anchor.
- Return a different `filename` from `createItem` and the system renames the local file (used for conflict
  copies when both sides created the same name).
- `modifyItem` gets `baseVersion`, the version the local edit started from; comparing its content version with
  the server's current one is how conflicts are found. Returning `shouldFetchContent = true` makes the system
  download the server's version for the original item.
- `NSError.fileProviderErrorForRejectedDeletion(of:)` makes the system restore an item instead of deleting it.
- `.serverUnreachable` and `.notAuthenticated` make the system back off until `signalErrorResolved` is called;
  Mountwell calls it when the network returns (NWPathMonitor in the extension) and when you press Try Again.
- `fetchPartialContents` must write the bytes at their real offsets in the returned file, with ranges aligned to
  the system's alignment; Mountwell reads ahead 8 MB.
- `NSFileProviderPage.initialPageSortedByName`/`ByDate` are the first-page markers; Mountwell's own page tokens
  are the last name returned.
- An empty `SUPublicEDKey` in Info.plist makes Sparkle fail at launch with an alert (not File Provider, but it
  blocks the test host).
