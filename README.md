# BatteryBullet

**Precision battery longevity, hardware charge control, and live power-telemetry instrument for Apple Silicon Macs (M1–M5).**

Built 100% natively in Swift, SwiftUI, AppKit, IOKit, and AppleSMC with an *Apple meets Teenage Engineering* industrial instrument aesthetic — zero Electron bloat, zero subscription paywalls, and full hardware visibility from USB-C PD voltage rails down to individual battery cell balance (`ΔmV`).

---

## Feature Comparison: BatteryBullet vs. AlDente

| Capability | **BatteryBullet (Free / Open Source)** | AlDente Free | AlDente Pro (Paid) |
| :--- | :---: | :---: | :---: |
| **Hardware Charge Limit (20–100%)** | **Yes** (M1–M5 adaptive SMC) | Yes | Yes |
| **Direct Wall Power Bypass** | **Yes** (0W battery rest) | Yes | Yes |
| **Sailing Mode (Hysteresis Band)** | **Yes** (configurable 1–30% drop) | No | Yes |
| **Heat Protection + Cooldown Hysteresis** | **Yes** (auto-pause + resume curve) | No | Yes |
| **One-Shot Top-Up to 100%** | **Yes** (auto-reverts afterward) | No | Yes |
| **Active Discharge + 15% Hard Safety Floor** | **Yes** (wall isolation via `CHIE`/`CH0I`) | No | Yes |
| **Guided 6-Stage Calibration Mode** | **Yes** (automated state machine) | No | Yes |
| **MagSafe 3 LED Smart Sync** | **Yes** (Auto / Off / Green / Amber / Sync) | No | Yes |
| **Sleep / Clamshell Charge Policies** | **Yes** (`IORegisterForSystemPower` + assertions) | No | Yes |
| **Live Animated Power Flow Schematic** | **Yes** (Wall -> Mac -> Battery watts/volts) | No | Basic |
| **3-Cell Individual Voltage Balance (`ΔmV`)** | **Yes** (`BC1V`/`BC2V`/`BC3V` live + grade) | No | No |
| **Full USB-C PD Rail Matrix (All PDOs)** | **Yes** (`UsbHvcMenu` active + offered rails) | No | No |
| **Unprivileged Per-App Energy Hogs** | **Yes** (live Watts + est. minutes saved) | No | No |
| **Context-Aware Smart Profiles** | **Yes** (Calendar Travel, Wi-Fi, Charger W, High-Load, Schedule) | No | Schedule only |
| **Battery Longevity Score & Cycle Projection** | **Yes** (0–100 score, S–C grade, months to 80%, CSV/JSON export) | No | Basic |
| **Native `bb` CLI with `--json` Output** | **Yes** (full control + telemetry scripting) | No | No |
| **`batterybullet://` Shortcuts & Raycast Scripts** | **Yes** (13 deep-link routes + bundled scripts) | No | Partial |
| **Competing Controller Conflict Detector** | **Yes** (AlDente, BatFi, `batt`, macOS `CHLT`) | No | No |
| **Price** | **$0 (Open Source)** | Free | Paid license / subscription |

---

## Architecture Overview

BatteryBullet separates unprivileged telemetry/UI from privileged SMC writes using a minimal root `LaunchDaemon` communicating over a local POSIX Unix domain socket with peer-UID verification (`getpeereid`).

```text
┌────────────────────────────────────────────────────────────────────────────┐
│  User Space (Unprivileged)                                                 │
│  ┌──────────────────────────────┐     ┌──────────────────────────────────┐ │
│  │ BatteryBullet.app (SwiftUI)  │     │ bb CLI / Raycast / Shortcuts     │ │
│  │ • MenuBarExtra (5 styles)    │     │ • ANSI instrument tables & JSON  │ │
│  │ • Live Power Flow & Charts   │     │ • batterybullet:// URL router    │ │
│  │ • Longevity & Smart Profiles │     └────────────────┬─────────────────┘ │
│  └──────────────┬───────────────┘                      │                   │
│                 │         BatteryBulletIPC             │                   │
│                 └──────────────────┬───────────────────┘                   │
│                                    │ AF_UNIX JSON-Lines                    │
│                       /var/run/batterybullet.sock                          │
├────────────────────────────────────┼───────────────────────────────────────┤
│  Privileged Helper (root LaunchDaemon — com.batterybullet.daemon)          │
│  ┌─────────────────────────────────▼─────────────────────────────────────┐ │
│  │ batterybulletd (/Library/PrivilegedHelperTools/batterybulletd)        │ │
│  │ • Deterministic ControlEngine (Limit, Sailing, Heat Guard, Top-Up,    │ │
│  │   Active Discharge w/ 15% safety floor, 6-stage Calibration, LED)     │ │
│  │ • SleepWatcher (IORegisterForSystemPower + IOPMAssertion)             │ │
│  │ • Persistent Policy Store (/Library/Application Support/BatteryBullet)│ │
│  └─────────────────────────────────┬─────────────────────────────────────┘ │
├────────────────────────────────────┼───────────────────────────────────────┤
│  Hardware Abstraction Layer        │                                       │
│  ┌─────────────────────────────────▼─────────────────────────────────────┐ │
│  │ BatteryBulletHardware + CSMCKit                                       │ │
│  │ • IOKit AppleSmartBattery (PowerTelemetryData, UsbHvcMenu, Capacity)  │ │
│  │ • AppleSMC Adaptive Driver (M1–M5 auto-probe, cell mV, thermals, LED) │ │
│  │ • EnergyMonitor (proc_pid_rusage) & ConflictDetector                  │ │
│  └───────────────────────────────────────────────────────────────────────┘ │
└────────────────────────────────────────────────────────────────────────────┘
```

### Swift Package Targets
- **`CSMCKit`**: Lightweight C bridge to `IOKit` `AppleSMC` (`IOConnectCallStructMethod` selector `2`).
- **`BatteryBulletCore`**: Shared `Codable`/`Sendable` models (`BatteryTelemetrySnapshot`, `ChargePolicy`, `DaemonCommand`, `LongevityReport`, `BatteryBulletPaths`).
- **`BatteryBulletHardware`**: `IOKitBatteryReader`, `SMCSensorReader`, adaptive `SMCHardwareController`, `EnergyMonitor`, and `ConflictDetector`.
- **`BatteryBulletIPC`**: POSIX `AF_UNIX` client/server (`UnixSocketIPC`) and native admin-prompt `DaemonInstaller`.
- **`BatteryBulletDaemon` (`batterybulletd`)**: 2-second hardware enforcement loop, `ControlEngine`, sleep assertions, and disk persistence.
- **`BatteryBulletIntelligence`**: `LongevityStore` (JSONL + daily rollups + CSV/JSON export), `LongevityAnalyzer`, context-aware `AutomationEngine`, and `URLSchemeRouter`.
- **`BatteryBulletApp`**: Native macOS 14+ SwiftUI + AppKit menu bar instrument and expandable 5-tab dashboard.
- **`BatteryBulletCLI` (`bb`)**: Scriptable terminal interface with human tables and `--json`.
- **`BatteryBulletSelfTest` (`bb-test`)**: Self-contained read-only hardware, daemon state-machine, IPC, and intelligence test suite.

---

## Build & Install

### Requirements
- **macOS 14.0 (Sonoma)** or newer (tested through macOS 27 / Apple M5)
- **Apple Silicon Mac** (M1, M2, M3, M4, or M5 series)
- **Xcode Command Line Tools** (Swift 5.10+)

### 1. Build & Package `BatteryBullet.app`
```bash
git clone https://github.com/gogonut6543/BatteryBullet.git
cd BatteryBullet

# Build release binaries, generate BatteryBullet.icns, assemble & codesign dist/BatteryBullet.app
Scripts/bundle.sh --release
```

> **Tip:** To use a custom SwiftPM build directory (for CI or parallel worktrees), set `SWIFTPM_SCRATCH_PATH=/tmp/bb-build` or pass `--scratch-path /tmp/bb-build`. Use `--debug` for faster local iteration.

### 2. Install App & `bb` CLI
```bash
Scripts/install-app.sh
```
This copies `dist/BatteryBullet.app` into `/Applications/BatteryBullet.app` and symlinks `bb` to `/usr/local/bin/bb` (falling back to `~/.local/bin/bb` if `/usr/local/bin` is not writable).

### 3. Install the Privileged SMC Helper Daemon
Telemetry works immediately without root, while writing AppleSMC charge limits, Active Discharge, and MagSafe LED overrides requires the `com.batterybullet.daemon` LaunchDaemon:

- **In-App (Recommended):** Open BatteryBullet -> **Dashboard** -> **System & Daemon** -> **Install Daemon** (triggers the standard macOS administrator authentication dialog).
- **Via Terminal:**
  ```bash
  sudo Scripts/install-daemon.sh
  ```

### 4. Uninstall & Restore Normal Charging
Uninstalling the daemon **always restores normal AppleSMC charging and MagSafe LED auto mode** before unloading:
```bash
sudo Scripts/uninstall-daemon.sh
rm -rf /Applications/BatteryBullet.app /usr/local/bin/bb
```

### Running Self-Tests
```bash
# Run all suites (read-only on live SMC hardware — never mutates your active charge state)
swift run bb-test
```

---

## `bb` CLI Reference

All inspection commands support `--json` for clean integration with `jq`, Raycast, or monitoring scripts.

| Command | Description |
| :--- | :--- |
| `bb status [--json]` | Live SoC, exact raw %, Wall/System/Battery watts, temp, active limit, and daemon state |
| `bb pd [--json]` | Connected USB-C adapter specs, negotiated V/A, and full `UsbHvcMenu` PDO rail table |
| `bb cells [--json]` | Individual cell voltages (`BC1V`/`BC2V`/`BC3V` in mV) and imbalance (`ΔmV`) balance grade |
| `bb hogs [--json]` | Real-time per-app CPU %, estimated wattage draw, and minutes saved if quit |
| `bb health [--json]` | Longevity Score (`0–100`), Grade (`S`–`C`), thermal/high-SoC stress audit, and cycle projection |
| `bb conflicts [--json]` | Scans for AlDente, BatFi, `batt`, and macOS Optimized Charging / `CHLT` conflicts |
| `bb limit <20-100>` | Sets the hardware charge limit percentage |
| `bb sail <on\|off> [drop]` | Toggles Sailing Mode hysteresis and optional drop band (`1–30`%) |
| `bb heat <on\|off> [maxC] [resumeC]` | Configures Heat Protection cutoff and cooldown resume temperatures (°C) |
| `bb topup [cancel]` | Starts a one-shot Top-Up to 100% (auto-reverts afterward), or cancels an active Top-Up |
| `bb discharge [--to <15-95> \| stop]` | Isolates AC wall power to actively discharge (enforces 15% safety floor), or stops discharging |
| `bb pause` / `bb resume` | Hard-pauses charging in direct wall bypass, or resumes policy enforcement |
| `bb led <auto\|off\|green\|amber\|sync>` | Controls the MagSafe 3 status LED directly or enables state-aware Smart Sync |
| `bb calibrate <start\|cancel\|status>` | Starts, cancels, or inspects the guided 6-stage battery calibration sequence |
| `bb profiles [list]` | Lists context-aware automation profiles and shows which profile currently matches |
| `bb daemon <status\|install\|uninstall>` | Inspects daemon socket/SMC status or invokes LaunchDaemon install/uninstall |
| `bb help` / `bb --version` | Prints usage guide or version |

### Shortcuts & Raycast Integration
BatteryBullet registers the `batterybullet://` URL scheme (`batterybullet://limit?percent=80`, `batterybullet://topup`, `batterybullet://discharge?to=50`, `batterybullet://led?mode=sync`, etc.) and ships ready-to-use Raycast scripts in [`Resources/Shortcuts/`](Resources/Shortcuts/). See [`Resources/Shortcuts/shortcuts-guide.md`](Resources/Shortcuts/shortcuts-guide.md) for the complete URL table and Apple Shortcuts recipes.

---

## Apple Silicon M1–M5 SMC Key Matrix

BatteryBullet dynamically probes the host SMC at startup and adapts across Apple Silicon generations without brittle hardcoded model checks. Multi-byte integers and floats on Apple Silicon are decoded little-endian.

| Subsystem | SMC Key(s) | Type / Size | Value / Encoding | Supported Generations & Notes |
| :--- | :--- | :---: | :--- | :--- |
| **Charge Inhibit (Tahoe+)** | `CHTE` | `ui32` / 4B | `01 00 00 00` inhibit, `00 00 00 00` allow | Apple Silicon macOS Tahoe+ (probed 1st) |
| **Charge Inhibit (Classic)** | `CH0B`, `CH0C` | `hex_` / 1B | `0x02` inhibit, `0x00` allow | Apple Silicon M1–M4 classic (probed 2nd) |
| **Charge Inhibit (M5 / New)** | `CH0J`, `CHLS` | privileged | Requires root (`0xe00002c1` if unprivileged) | Apple M5 & newer PMU firmware (probed 3rd/4th) |
| **Active Discharge / Bypass** | `CHIE` | `hex_` / 1B | `0x00` normal, `0x08` disable AC adapter | Modern M2–M5 (`attr=0xd4`, writable); also charge-inhibit fallback |
| **Active Discharge (Classic)** | `CH0I` | `hex_` / 1B | `0x01` isolate AC, `0x00` normal | Classic M1–M2 fallback when `CHIE` unavailable |
| **MagSafe 3 LED** | `ACLC` | `ui8 ` / 1B | `0x00` auto, `0x01` off, `0x03` green, `0x04` amber | All MagSafe 3 Apple Silicon MacBooks (`attr=0xd4`) |
| **Hardware Limit / Reason** | `CHLT`, `CHNC` | `hex_` / 3B, 8B | `CHLT[0]` = hardware % cap; `CHNC` = NotChargingReason bitmask | Read-only verification & conflict detection (`0x01000000` = software inhibit) |
| **Individual Cell Voltages** | `BC1V`, `BC2V`, `BC3V` (`BC4V`) | `ui16` / 2B | Little-endian millivolts (e.g., `4185 mV`); pack bounds `BCMV`/`BCMW` | M1–M5 packs (3-cell or 4-cell auto-detected) |
| **Battery Thermals** | `TB0T`, `TB1T`, `TB2T`, `B0AT` | `flt ` / 4B, `ui16` / 2B | `TB*T`: IEEE-754 LE °C; `B0AT`: `0.1 K` (e.g. `3003` -> `27.15°C`) | M1–M5 multi-sensor thermal averaging for Heat Protection |
| **Power Rails** | `PDTR`, `PSTR`, `PBAT` | `flt ` / 4B | IEEE-754 LE Watts (DC-In, System Total, Battery) | Cross-checked against IOKit `PowerTelemetryData` |
| **Cooling Fans** | `FNum`, `F0Ac`, `F0Mn`, `F0Mx` | `ui8 `, `flt ` | Fan count & actual/min/max RPM | Active-cooled MacBook Pro (returns `0` fans on MacBook Air) |

---

## Conflict Resolution Guide

Only **one** battery charge controller should write AppleSMC keys at a time. Multiple daemons fighting over `CHTE`/`CH0B`/`CHIE`/`ACLC` can cause rapid charge cycling or stuck MagSafe LEDs. Run `bb conflicts` (or check **Dashboard -> System & Daemon**) to audit your Mac.

### AlDente / AlDente Pro
1. Open AlDente, reset its charge limit to **100%**, disable Sailing Mode / Heat Protection, and quit the app.
2. Disable or remove the privileged AlDente helper so it does not keep rewriting SMC keys in the background:
   ```bash
   sudo launchctl bootout system /Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist 2>/dev/null || true
   sudo rm -f /Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist \
              /Library/PrivilegedHelperTools/com.apphousekitchen.aldente-pro.helper
   ```

### BatFi
1. Open BatFi -> **Settings** -> turn off **Manage Charging** (or quit BatFi and disable Launch at Login).
2. Unload its helper via BatFi's built-in uninstaller or `sudo launchctl bootout system /Library/LaunchDaemons/software.micropixels.BatFi.Helper.plist`.

### `batt` CLI Daemon
```bash
sudo batt disable
sudo brew services stop batt   # if installed via Homebrew
```

### macOS Native "Optimized Battery Charging"
macOS's built-in ML charge limiter writes its own firmware cap (`CHLT` / `NotChargingReason`) and may pause charging at 80% even when you trigger a BatteryBullet Top-Up:
1. Open **System Settings -> Battery**.
2. Click the **ⓘ** info button next to **Battery Health**.
3. Toggle **Optimized Battery Charging** **Off** so BatteryBullet has clean, deterministic control.

---

## Privacy & Permissions

- **100% Local & Offline:** Telemetry history (`~/Library/Application Support/BatteryBullet/`), automation profiles, and exports never leave your Mac.
- **Optional Calendar Access (`NSCalendarsFullAccessUsageDescription`):** Used *only* if you enable the **Travel Ready** profile to scan upcoming event titles for travel keywords (e.g. `flight`, `airport`, `trip`) and automatically Top-Up before departure.
- **Optional Location Access (`NSLocationWhenInUseUsageDescription`):** Required by macOS solely to read the current Wi-Fi network SSID via `CoreWLAN` for optional Wi-Fi location profiles. Coordinates are never read, stored, or transmitted.

---

## License

MIT — see [LICENSE](LICENSE).
