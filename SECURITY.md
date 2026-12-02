# Security Policy

## Architecture & Privilege Separation

BatteryBullet splits unprivileged UI/telemetry from privileged hardware actuation:

- **`BatteryBullet.app` & `bb` CLI (Unprivileged):** Run as the signed-in macOS user. Live battery telemetry, Apple Silicon `IOReport` power rails, Sleep Forensics, connected accessory batteries, Adaptive Routine Trainer, and macOS 27 native 80–100% charge limiting require **zero root privileges**.
- **`batterybulletd` (Optional Root `LaunchDaemon`):** Installed at `/Library/PrivilegedHelperTools/batterybulletd` under label `com.batterybullet.daemon` only when explicitly authorized via macOS administrator prompt or `sudo Scripts/install-daemon.sh`. Needed only for AppleSMC hardware actuation (sub-80% / exact charge limits, Active Discharge, Cool-Charge fan curves, MagSafe 3 LED control, and Automatic Low Power Mode).

## IPC Authentication (`/var/run/batterybullet.sock`)

- Communication between user-space clients (`BatteryBullet.app`, `bb`) and `batterybulletd` uses a local POSIX `AF_UNIX` stream socket (`/var/run/batterybullet.sock`) carrying bounded JSON-lines messages (max 1 MiB, enforced read/write timeouts).
- On every accepted connection, `batterybulletd` verifies the connecting process's kernel-attested UID via `getpeereid(2)` (`Sources/BatteryBulletIPC/UnixSocketIPC.swift`).
- Only UID `0` (root), the daemon's own effective UID, or the active macOS console user (owner of `/dev/console`) is authorized; all other local users are rejected.
- No network sockets are opened and no remote telemetry or update endpoints are contacted.

## Hardware Safety Guarantees

- **Active Discharge Safety Floor:** Wall-isolation discharge enforces a hard 15% state-of-charge floor and is cleared on cold boot so a reboot never starts with AC power isolated (`Sources/BatteryBulletDaemon/PolicyPersistence.swift`).
- **Fan Curve Bounds & Auto-Restore:** Cool-Charge SMC fan targets (`F0md`/`F0Tg`) are strictly clamped to the hardware's reported `[F0Mn, F0Mx]` range and automatically restored to macOS system control (`F0md = 0x00`) on sleep, daemon exit, or uninstall.
- **Clean Hardware Restoration on Uninstall:** Both the in-app uninstaller, `Scripts/uninstall-daemon.sh`, and the Homebrew Cask definition (`Resources/Homebrew/batterybullet.rb`) unload the daemon and execute `batterybulletd --restore-hardware` before deleting the helper binary so normal macOS charging, native charge limits (`100%`), MagSafe LED auto mode, and automatic fan control are restored.

## Privacy & Local Data

- 100% local and offline — zero analytics, crash reporting, or cloud sync.
- Sleep Forensics redacts `/Users/<username>` home paths from `pmset` assertion text (`Sources/BatteryBulletHardware/SleepForensicsReader.swift`).
- Optional Calendar (`NSCalendarsFullAccessUsageDescription`) and Location (`NSLocationWhenInUseUsageDescription`, required by macOS to read Wi-Fi SSIDs) permissions are strictly opt-in and never leave the device.
- Release builds produced by `Scripts/bundle.sh --release` remap source paths (`-debug-prefix-map` / `-file-prefix-map`) and strip debug symbol tables (`strip -S`) before signing.

## Reporting a Vulnerability

If you discover a security vulnerability — especially involving `batterybulletd` privilege boundaries, IPC authorization, installer scripts, or unsafe SMC actuation — please **do not** open a public GitHub issue.

Instead, report it privately via [GitHub Security Advisories](https://github.com/gogonut6543/BatteryBullet/security/advisories/new) with:

- Affected BatteryBullet version / commit hash and macOS version + Apple Silicon model
- Reproduction steps or proof of concept
- Expected impact and any suggested remediation

We aim to acknowledge reports within 72 hours and coordinate a fix before public disclosure.
