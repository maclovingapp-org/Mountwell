<p align="center">
  <a href="https://macloving.app/apps/mountwell"><img src="docs/icon.png" width="128" height="128" alt="Mountwell app icon"></a>
</p>

<h1 align="center">Mountwell for Mac</h1>

<p align="center"><strong>Put S3 buckets, SFTP servers and WebDAV shares in Finder's sidebar and work with them like a drive.</strong></p>

<p align="center">
  <img alt="macOS: 26+" src="https://img.shields.io/badge/macOS-26%2B-1f6feb">
  <img alt="Mac: Apple silicon" src="https://img.shields.io/badge/Mac-Apple%20silicon-444">
  <img alt="License: GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-2ea043">
  <img alt="Price: Free" src="https://img.shields.io/badge/Price-Free-8957e5">
</p>

<p align="center">
  <a href="https://macloving.app/download/mountwell"><strong>Download</strong></a> ·
  <a href="https://macloving.app/apps/mountwell">Website</a> ·
  <a href="#features">Features</a> ·
  <a href="#questions">Questions</a> ·
  <a href="https://macloving.app/support">Support</a>
</p>

S3-compatible storage, SFTP and WebDAV as Finder locations. Files download when you open them and upload when you save.

<!-- screenshot: docs/screenshot-light.png and docs/screenshot-dark.png go here once they exist -->

## What it does

Mountwell adds each bucket, server or share you connect as a location in Finder's sidebar. Files show as placeholders until you open them. Opening a file downloads it, and saving uploads your change in the background, so you can use the apps you already have.

Choose Keep Downloaded on the files and folders you need offline, and Remove Download to free the space again. A menu bar panel shows each connection's state, current transfers and any problem, with Try Again and Pause. When a file changed both on this Mac and on the server, Mountwell keeps both copies instead of overwriting one.

Use it to:

- Browse and open files on S3-compatible storage, SFTP servers and WebDAV shares from Finder
- Save in any app and have the change uploaded in the background
- Keep chosen files and folders available offline
- Limit how much space downloaded files take on this Mac

## Features

- **Three kinds of storage:** S3-compatible buckets (with path-style addresses for self-hosted servers), SFTP servers with password or SSH key sign-in, and WebDAV shares.
- **Locations in Finder:** Each connection appears in Finder's sidebar under Locations. Files download when you open them and show a cloud badge until then.
- **Uploads when you save:** Changes upload in the background. WebDAV and SFTP write a hidden temporary file and move it into place, and S3 objects appear only once complete.
- **Resumes after a dropped connection:** S3 multipart uploads and SFTP uploads pick up where they stopped. Large files are streamed, never read whole into memory.
- **Keep Downloaded:** Control-click a file or folder and choose Keep Downloaded to keep it on this Mac. Remove Download frees the space.
- **A limit for downloaded files:** Set a limit from 2 GB to 100 GB. Past it, Mountwell removes the least recently used downloads from this Mac. They stay on the server.
- **Conflicts keep both:** If a file changed on this Mac and on the server, the server's version keeps its name and yours is saved next to it as a conflict copy.
- **Menu bar status:** See each connection's state, uploads and downloads, and problems in one panel, with Try Again and Pause.
- **Works offline:** When a server can't be reached, folders you've opened before still show what was last seen, and your changes wait until it's back.

## Install

1. [Download Mountwell](https://macloving.app/download/mountwell) from macloving.app.
2. Open the disk image and drag Mountwell to Applications.
3. Open it. Mountwell checks macloving.app for updates and installs them when you agree.

The download is signed and notarized by Apple. It's free, with no Macloving account.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon
- Mountwell's Finder locations must be turned on once in System Settings › General › Login Items & Extensions if macOS doesn't do it on its own.

### Permissions

| Permission | Why |
| --- | --- |
| File Provider extension | macOS may ask once to allow Mountwell's Finder extension, usually when you add your first connection. It lets Finder show your connections as locations. If a location doesn't appear, turn Mountwell on under File Providers in System Settings. |
| A file you choose | Only when you sign in to an SFTP server with an SSH key: you pick the private key file, and a copy is stored in your Keychain. |

## Privacy

- **Network:** Mountwell connects only to the servers you add, and to macloving.app to check for updates.
- **Your data:** No analytics or tracking. Connection details stay on this Mac; passwords, secret keys and private keys are kept in your Keychain. Logs never contain file contents or file names.

Read the full [privacy policy](https://macloving.app/privacy).

## Questions

### Does Mountwell copy my whole bucket or server to this Mac?

No. Files are placeholders until you open them. Only what you open, or mark Keep Downloaded, takes space, and you can set a limit for downloaded files in Settings.

### Which S3 services work?

Any service with an S3-compatible API, hosted or self-hosted. Most self-hosted servers need the path-style addresses option turned on.

### What happens when I remove a connection?

It disappears from Finder and its downloaded copies are deleted from this Mac. Nothing on the server is changed. If some changes haven't uploaded yet, Mountwell asks whether to keep them in a folder or discard them.

### How does it notice changes made on the server?

A folder is checked whenever Finder shows it, and folders you opened recently are checked every 1, 5 or 15 minutes, as set in Settings.

## Build from source

You need Xcode 27 or later.

```bash
git clone https://github.com/maclovingapp-org/Mountwell.git
cd Mountwell
open Mountwell.xcodeproj
```

Pick the **Mountwell** scheme, choose your own team under Signing & Capabilities, and press Run.

[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) explains how the code is laid out and tested.

## Help and contributing

- Found a bug or have an idea? [Open an issue](https://github.com/maclovingapp-org/Mountwell/issues).
- Want to send a change? Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Found a security problem? Please report it privately. [SECURITY.md](SECURITY.md) explains how.

## More free Mac apps from Macloving

- [ArchiveKit](https://macloving.app/apps/archivekit): A focused archive studio for the Mac.
- [DietPDF](https://macloving.app/apps/dietpdf): Make PDFs smaller without losing what matters.
- [Maestro PDF](https://github.com/maclovingapp-org/maestropdf): Read, edit and sign PDFs, all on your Mac.
- [NAS Guy](https://github.com/maclovingapp-org/NASGuy): Your NAS. Handled.

See [all apps](https://macloving.app/apps).

## License

Mountwell is released under the [GPL-3.0 license](LICENSE). Third-party parts keep their own licenses.

The Macloving and Mountwell names, logos and icons are not covered by that license. Please use your own if you publish a changed version.

© 2026 Macloving, a Space Cherries LLC product.
