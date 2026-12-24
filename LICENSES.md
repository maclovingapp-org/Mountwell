# Licences

Mountwell's own code: GPL-3.0 (see LICENSE). © 2026 Macloving, a Space Cherries LLC product.

Bundled or linked third-party software (all permissive; versions pinned in `Packages/MountwellKit/Package.swift`,
`Package.resolved` and the Xcode project's `Package.resolved`):

| Component | Version | Licence | Used for |
|---|---|---|---|
| Manrope (font) | variable, Google Fonts repository | SIL Open Font License 1.1 (`App/Resources/Fonts/Manrope-OFL.txt`) | Interface typeface |
| Citadel | 0.12.1 | MIT | SSH and SFTP client |
| swift-nio-ssh (Wellz26 fork, used by Citadel) | 0.3.8 | Apache 2.0 | SSH protocol |
| swift-nio | 2.106.1 | Apache 2.0 | Networking for SSH |
| swift-crypto (includes BoringSSL) | 3.15.1 | Apache 2.0 (BoringSSL: OpenSSL/ISC-style) | SSH key types, RSA |
| swift-asn1, swift-atomics, swift-collections, swift-log, swift-system | as resolved | Apache 2.0 | Dependencies of the above |
| BigInt | 5.7.0 | MIT | Dependency of Citadel |
| Sparkle (through MaclovingKit) | 2.10.x | MIT | Updates |
| MaclovingKit | 1.0.0 | MIT, https://github.com/maclovingapp-org/macloving-kit | About window, onboarding, updates |

SQLite is the system library (public domain). No GPL, AGPL or paid components.

Test-only (not shipped): `script/test-servers/s3server.py` (own code, Python standard library), the Mac's own
Apache httpd with mod_dav and OpenSSH sshd.
