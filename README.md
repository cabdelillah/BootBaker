# BootBaker

A native macOS app (SwiftUI) that makes bootable USB drives from an ISO.

- **Windows installer mode** (Windows 10/11 ISOs): erases the drive as FAT32 (MBR for UEFI + legacy BIOS, or GPT for UEFI only), copies the ISO's files, and splits `sources/install.wim` into `.swm` parts when it is over FAT32's 4 GB limit (with the bundled wimlib). `install.esd` over 4 GB is converted to a WIM first. Optional Windows Setup tweaks (skip TPM/Secure Boot/RAM checks, offline local account, privacy questions, BitLocker auto-encryption, region) are written as `autounattend.xml`. Runs as your user; no root.
- **Raw image mode** (Linux ISOs, `.img`): byte-for-byte write to `/dev/rdiskN` with optional read-back SHA-256 verification, done by a privileged helper (`BootBakerHelper`, a launchd daemon registered with `SMAppService`).
- Quick or thorough verification, progress with speed and ETA, eject with Spotlight disabled and forced unmount when needed, notifications, Dock badge, sleep prevention, checksum tool (SHA-256 / SHA-1 / MD5).

## Safety

Only `diskutil list external physical` disks are offered. Internal, virtual, startup and source-image disks are refused, both in the app and again inside the helper. Erasing needs the device name (e.g. `disk4`) typed in a confirmation sheet. The helper accepts XPC connections only from this app signed by the same team.

## Building

Requires Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen generate
xcodebuild -project BootBaker.xcodeproj -scheme BootBaker -configuration Release -derivedDataPath build/DD build
```

Signing uses team `S9BZ85Q3P3` (set in `project.yml`). The helper's code-signing requirement in `Sources/Shared/HelperProtocol.swift` must match the team.

To update the bundled wimlib: `brew upgrade wimlib && scripts/vendor-wimlib.sh`.

The app icon is rendered by `swift scripts/make-icon.swift Sources/BootBaker/Resources/Assets.xcassets/AppIcon.appiconset`.

## Licences

BootBaker bundles wimlib by Eric Biggers (`wimlib-imagex` GPLv3+, `libwim` LGPLv3+). Their licence files ship in `Contents/Resources/wimlib`; source is at https://wimlib.net/.
