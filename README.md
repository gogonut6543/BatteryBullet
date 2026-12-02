<div align="center">

<img src="docs/screenshots/icon-256.png" alt="BatteryBullet App Icon" width="128" height="128" />

# BatteryBullet

**Precision battery longevity, hardware charge control, and live power-telemetry instrument for Apple Silicon Macs (M1–M5).**

[![macOS 14–27](https://img.shields.io/badge/macOS-14%20Sonoma%20%E2%80%93%2027-111215?style=flat-square&logo=apple&logoColor=white)](https://github.com/gogonut6543/BatteryBullet/releases)
[![Apple Silicon M1–M5](https://img.shields.io/badge/Apple%20Silicon-M1%20%E2%80%93%20M5-FF5500?style=flat-square)](https://github.com/gogonut6543/BatteryBullet)
[![Version 2.0.0](https://img.shields.io/badge/Release-v2.0.0-18C964?style=flat-square)](https://github.com/gogonut6543/BatteryBullet/releases/latest)
[![Swift Native](https://img.shields.io/badge/Swift%205.10-100%25%20Native-F05138?style=flat-square&logo=swift&logoColor=white)](#architecture-overview)
[![License: MIT](https://img.shields.io/badge/License-MIT-0EA5E9?style=flat-square)](LICENSE)

*Built 100% natively in Swift, SwiftUI, AppKit, IOKit, IOReport, and AppleSMC — zero Electron bloat and zero Swift Charts GPU overhead (path-drawn `LightweightCharts`, `PaneDeck` + `@Observable` instant pane switching, full AppKit `NSWindow` teardown on close: ~18 MB RAM / ~0.3% CPU in menu bar, ~43–70 MB peak dashboard RAM, 0.0% idle when closed), two live-switchable themes (**System Settings** & **Studio Instrument**), and full hardware visibility from USB-C PD voltage rails down to individual cell balance (`ΔmV`) and silicon power rails (`CPU / GPU / ANE / DRAM`).*

[Download v2.0.0](https://github.com/gogonut6543/BatteryBullet/releases/latest) · [Screenshots](#screenshots) · [vs. AlDente Pro](#batterybullet-v20-vs-aldente) · [CLI Reference](#bb-cli-reference) · [SMC Key Matrix](#apple-silicon-m1m5-smc--native-limit-matrix)

</div>

---

## Screenshots

BatteryBullet includes **two live-switchable interface themes** (switch anytime in **Settings -> General -> Appearance**, or launch with `--theme system` / `--theme studio`):

- **System Settings (Default)** — Calm, authentic native macOS Control Center popover and grouped `NavigationSplitView` Settings window with progressive disclosure.
- **Studio Instrument** — High-density hardware telemetry console with live power flow schematics, oscilloscope charts, and rail instrumentation.

### 1. System Settings Theme *(Default — Native macOS)*

<div align="center">
  <table>
    <tr>
      <td align="center" width="50%">
        <img src="docs/screenshots/system-popover-light.png" alt="BatteryBullet System Settings Popover (Light Mode)" width="300" /><br />
        <sub><b>Control Center Popover — Light Mode</b><br />Native macOS battery menu, aligned limit stops, quick actions, and quiet telemetry</sub>
      </td>
      <td align="center" width="50%">
        <img src="docs/screenshots/system-popover-dark.png" alt="BatteryBullet System Settings Popover (Dark Mode)" width="300" /><br />
        <sub><b>Control Center Popover — Dark Mode</b><br />Clean dark vibrancy with connected accessories and ⌘⇧B HUD toggle</sub>
      </td>
    </tr>
  </table>
</div>

| Battery Settings — Light Mode | Battery Settings — Dark Mode |
| :---: | :---: |
| ![System Settings Battery Light](docs/screenshots/system-settings-battery-light.png) | ![System Settings Battery Dark](docs/screenshots/system-settings-battery-dark.png) |
| Native grouped `Form` layout with charge limit slider, Sailing Mode, Heat Protection, MagSafe LED, Cool-Charge Fan, and expandable USB-C PD rails | Identical calm native macOS hierarchy in Dark Mode with progressive `DisclosureGroup` hardware details |

| Power & Usage — Dark Mode | Battery Health — Dark Mode |
| :---: | :---: |
| ![System Settings Power & Usage](docs/screenshots/system-settings-power-dark.png) | ![System Settings Battery Health](docs/screenshots/system-settings-health-dark.png) |
| Live adapter/system/battery wattage, path-drawn power/thermal chart, Apple Silicon `CPU / GPU / Neural Engine / Memory` breakdown, energy consumers, and Sleep History | Capacity health, cycle count, pack DC internal resistance (`mΩ`), 14-day capacity/temperature/resistance trends, individual cell voltages (`ΔmV`), and guided calibration |

### 2. Studio Instrument Theme *(Live-Switchable Hardware Console)*

<div align="center">
  <table>
    <tr>
      <td align="center" width="50%">
        <img src="docs/screenshots/popover-dark.png" alt="BatteryBullet Studio Instrument Popover (Dark Mode)" width="360" /><br />
        <sub><b>Studio Popover — Dark Mode</b><br />Live wall bypass schematic, 5% detent slider, quick actions, and connected devices</sub>
      </td>
      <td align="center" width="50%">
        <img src="docs/screenshots/popover-light.png" alt="BatteryBullet Studio Instrument Popover (Light Mode)" width="360" /><br />
        <sub><b>Studio Popover — Light Mode</b><br />Anodized aluminum surface with Signal Orange hardware limit detent</sub>
      </td>
    </tr>
  </table>
</div>

| Power Flow, Silicon Rails & Sleep Forensics | Charge Control, Cool-Charge Fan & USB-C Matrix |
| :---: | :---: |
| ![Power Flow Dashboard](docs/screenshots/dashboard-power-dark.png) | ![Charge & Hardware Dashboard](docs/screenshots/dashboard-charge-dark.png) |
| Live oscilloscope, `CPU/GPU/ANE/DRAM` power rails, Per-App Energy Hogs, and Overnight Vampire-Drain Detective | Charge limit dial, Cool-Charge SMC fan curve, named USB-C charger fingerprint & throttled-cable audit, 5-PDO rail matrix, and 3-cell `ΔmV` balance |

<details>
<summary><b>More Studio Instrument Views — Smart Profiles, Longevity, System &amp; Light Mode</b></summary>
<br />

| Auto-Switching Smart Profiles & Routine Trainer | Longevity Score, Thermal Audit & Internal Resistance |
| :---: | :---: |
| ![Smart Profiles Dashboard](docs/screenshots/dashboard-profiles-dark.png) | ![Longevity & Health Dashboard](docs/screenshots/dashboard-longevity-dark.png) |
| Anti-flap auto-switching profiles, Adaptive Routine Trainer with Just-in-Time pre-charge, and automatic Low Power Mode | Composite Longevity Score (`S`–`C`), capacity & thermal trends, cycle-to-80% projection, and live pack DC resistance (`mΩ`) |

| System & Daemon (Launch at Login, HUD, Notifications & SMC Keys) | Power Flow Dashboard — Light Mode |
| :---: | :---: |
| ![System & Daemon Dashboard](docs/screenshots/dashboard-system-dark.png) | ![Power Flow Light Mode](docs/screenshots/dashboard-power-light.png) |

</details>

---

## BatteryBullet v2.0 vs. AlDente

| Capability | **BatteryBullet v2.0 (Open Source)** | AlDente Free | AlDente Pro (Paid) |
| :--- | :---: | :---: | :---: |
| **Dual Live-Switchable Themes** | **Yes** (`System Settings` native macOS + `Studio Instrument` console) | No | No |
| **Hardware Charge Limit (20–100%)** | **Yes** (M1–M5 adaptive SMC) | Yes | Yes |
| **macOS 27 / Apple M5 Native Firmware Limit** | **Yes** (`NativeChargeLimit`, survives sleep & reboot) | No | Partial |
| **Direct Wall Power Bypass** | **Yes** (`0W` battery rest) | Yes | Yes |
| **Sailing Mode (Hysteresis Band)** | **Yes** (configurable 1–30% drop) | No | Yes |
| **Heat Protection + Cooldown Hysteresis** | **Yes** (auto-pause + resume curve) | No | Yes |
| **Cool-Charge Acoustic SMC Fan Curve** | **Yes** (`F0md`/`F0Tg` thermal & fast-charge assist + safe auto-restore) | No | No |
| **One-Shot Top-Up to 100%** | **Yes** (auto-reverts afterward) | No | Yes |
| **Active Discharge + 15% Hard Safety Floor** | **Yes** (wall isolation via `CHIE`/`CH0I`) | No | Yes |
| **Guided 6-Stage Calibration Mode** | **Yes** (automated state machine) | No | Yes |
| **MagSafe 3 LED Smart Sync** | **Yes** (Auto / Off / Green / Amber / Smart Sync) | No | Yes |
| **Apple Silicon Power Rail Breakdown** | **Yes** (live `CPU / GPU / ANE / DRAM / Other` W via `IOReport`) | No | No |
| **Overnight Vampire-Drain Detective** | **Yes** (24–48h Sleep Forensics, DarkWakes, wake culprits & assertions) | No | No |
| **3-Cell Individual Voltage Balance (`ΔmV`)** | **Yes** (`BC1V`/`BC2V`/`BC3V` live + balance grade) | No | No |
| **Pack DC Internal Resistance (`mΩ`)** | **Yes** (live `ΔV/ΔI` load-step resistance + trend sparkline) | No | No |
| **Full USB-C PD Rail Matrix + Charger Fingerprints** | **Yes** (all PDOs, named bricks, throttled-cable warnings, profile binding) | No | No |
| **Connected Bluetooth & HID Devices Hub** | **Yes** (AirPods L/R/Case, Magic Keyboard/Trackpad/Mouse, controllers) | No | No |
| **Unprivileged Per-App Energy Hogs** | **Yes** (live Watts + est. battery minutes saved if quit) | No | No |
| **Floating Telemetry Mini-HUD (`⌘⇧B`)** | **Yes** (translucent all-Spaces pill with Wall/Sys/Bat/CPU/GPU/Temp/RPM) | No | No |
| **Auto-Switching Smart Profiles & Routine Trainer** | **Yes** (Charger, Calendar Travel, Wi-Fi, High-Load, Schedule + Just-in-Time pre-charge) | No | Schedule only |
| **Automatic Low Power Mode (Battery / AC)** | **Yes** (threshold trigger + non-intrusive AC restore) | No | No |
| **Smart Native Notifications & Launch at Login** | **Yes** (rate-limited cable, heat, hog, travel, accessory alerts + `SMAppService`) | No | Partial |
| **Native `bb` CLI with `--json` Output** | **Yes** (24 subcommands + `help`/`--version` for control & telemetry scripting) | No | No |
| **`batterybullet://` Shortcuts & Raycast Scripts** | **Yes** (19+ deep-link routes + bundled Raycast commands) | No | Partial |
| **Competing Controller Conflict Detector** | **Yes** (AlDente, BatFi, `batt`, macOS Optimized Charging) | No | No |
| **Price** | **$0 (MIT Open Source)** | Free | Paid license / subscription |

---

## Quick Download & Install

### Requirements
- **macOS 14.0 (Sonoma)** or newer (verified through **macOS 27** on **Apple M5**)
- **Apple Silicon Mac** (M1, M2, M3, M4, or M5 series)

### Option 1 — Download GitHub Release (DMG / ZIP)
1. Grab **`BatteryBullet-v2.0.0-arm64.dmg`** (or `.zip`) from the [**GitHub Releases**](https://github.com/gogonut6543/BatteryBullet/releases/latest) page.
2. Open the DMG and drag **BatteryBullet.app** into **Applications**.
3. On first launch of an ad-hoc signed open-source build, right-click **BatteryBullet.app** -> **Open** (or clear quarantine via `xattr -dr com.apple.quarantine /Applications/BatteryBullet.app`).
4. Optional: symlink the bundled `bb` CLI into your `PATH`:
   ```bash
   # Apple Silicon (Homebrew PATH — no sudo needed if /opt/homebrew/bin exists):
   ln -sf /Applications/BatteryBullet.app/Contents/MacOS/bb /opt/homebrew/bin/bb

   # Or standard /usr/local/bin:
   sudo mkdir -p /usr/local/bin && sudo ln -sf /Applications/BatteryBullet.app/Contents/MacOS/bb /usr/local/bin/bb
   ```

### Option 2 — Build from Source
Requires Xcode Command Line Tools (`Swift 5.10+`):
```bash
git clone https://github.com/gogonut6543/BatteryBullet.git
cd BatteryBullet

# Build release binaries, strip debug paths, generate BatteryBullet.icns, assemble & codesign dist/BatteryBullet.app
Scripts/bundle.sh --release

# Install to /Applications/BatteryBullet.app and symlink 'bb' CLI
Scripts/install-app.sh
```

> **Packaging a GitHub Release:** Run `Scripts/release.sh` to build `dist/BatteryBullet-v2.0.0-arm64.zip`, `dist/BatteryBullet-v2.0.0-arm64.dmg`, `dist/SHA256SUMS.txt`, and `dist/RELEASE_NOTES.md` in one step. Set `SWIFTPM_SCRATCH_PATH=/tmp/bb-build` (or pass `--scratch-path`) to isolate SwiftPM build artifacts.

### Option 3 — Homebrew Tap Cask Template
A ready-to-publish Homebrew Cask definition (including hardware-safe daemon restoration on uninstall) is provided at [`Resources/Homebrew/batterybullet.rb`](Resources/Homebrew/batterybullet.rb). Because modern Homebrew requires Casks to be installed from a tap rather than a local `.rb` path, copy it to `Casks/batterybullet.rb` in a tap repository and update `sha256` from `dist/SHA256SUMS.txt` once a GitHub Release is published.

### Installing the Privileged Helper Daemon
All telemetry, silicon power rails, Sleep Forensics, connected devices, Routine Trainer, and macOS 27 native 80–100% charge limiting work **immediately without root**. Installing the minimal `com.batterybullet.daemon` LaunchDaemon unlocks sub-80% / exact charge limits, Active Discharge, Cool-Charge SMC fan curves, Automatic Low Power Mode, and MagSafe 3 LED control:

- **In-App (Recommended):**
  - *System Settings theme (default):* Click BatteryBullet in the menu bar -> **BatteryBullet Settings…** -> **General** -> **Install Privileged Helper…** *(uses the standard macOS administrator dialog)*.
  - *Studio Instrument theme:* Open **Dashboard** -> **System & Daemon** -> **Install Privileged Daemon**.
- **Via Terminal:**
  ```bash
  sudo Scripts/install-daemon.sh
  ```

### Clean Uninstall (Always Restores Normal Charging & Auto Fans)
Uninstalling the daemon **automatically restores normal charging, native limit (100%), MagSafe LED auto mode, and automatic macOS fan control (`F0md = 0x00`)** before unloading:
```bash
sudo Scripts/uninstall-daemon.sh
rm -rf /Applications/BatteryBullet.app /opt/homebrew/bin/bb /usr/local/bin/bb
```

### Running Self-Tests
```bash
# Strictly read-only on live SMC hardware — never mutates your active charge or fan state
swift run bb-test --all
```

---

## Architecture Overview

BatteryBullet separates unprivileged UI, telemetry, and intelligence from privileged hardware actuation using a compact root `LaunchDaemon` communicating over a local POSIX Unix domain socket with `getpeereid` peer-UID authorization.

```text
┌──────────────────────────────────────────────────────────────────────────────┐
│  User Space (Unprivileged)                                                   │
│  ┌────────────────────────────────────┐   ┌────────────────────────────────┐ │
│  │ BatteryBullet.app (SwiftUI+AppKit) │   │ bb CLI / Raycast / Shortcuts   │ │
│  │ • MenuBarExtra (5 live styles)     │   │ • 24 commands (+ help/version) │ │
│  │ • System Settings & Studio Themes  │   │ • --json output on all reads   │ │
│  │ • PaneDeck + LightweightCharts     │   │ • batterybullet:// URL router  │ │
│  │ • Floating Mini-HUD (⌘⇧B) & Alerts │   └───────────────┬────────────────┘ │
│  └──────────────────┬─────────────────┘                   │                  │
│                     │           BatteryBulletIPC          │                  │
│                     └───────────────────┬─────────────────┘                  │
│                                         │ AF_UNIX JSON-Lines                 │
│                            /var/run/batterybullet.sock                       │
├─────────────────────────────────────────┼────────────────────────────────────┤
│  Privileged Helper (root LaunchDaemon — com.batterybullet.daemon)            │
│  ┌──────────────────────────────────────▼──────────────────────────────────┐ │
│  │ batterybulletd (/Library/PrivilegedHelperTools/batterybulletd)          │ │
│  │ • Adaptive 2s active / 8s steady ControlEngine (Limit, Sailing, Heat,   │ │
│  │   Top-Up, Active Discharge w/ 15% floor, Calibration, LED Sync)         │ │
│  │ • Non-blocking macOS 27 NativeChargeLimit confirmation state machine    │ │
│  │ • Cool-Charge Acoustic Fan Engine (F0md/F0Tg hysteresis + safe restore) │ │
│  │ • Automatic Low Power Mode (pmset) & SleepWatcher (IORegisterForPower)  │ │
│  └──────────────────────────────────────┬──────────────────────────────────┘ │
├─────────────────────────────────────────┼────────────────────────────────────┤
│  Hardware & Telemetry Layer             │                                    │
│  ┌──────────────────────────────────────▼──────────────────────────────────┐ │
│  │ BatteryBulletHardware + CSMCKit (C / Objective-C / Swift)               │ │
│  │ • NativeChargeLimit & LocalNativeControl (macOS 27 via BBNativeLimit.m) │ │
│  │ • AppleSMC Adaptive Driver (M1–M5 auto-probe, cells, thermals, fans)    │ │
│  │ • IOReportPowerReader (CPU / GPU / ANE / DRAM / Other Energy Model)     │ │
│  │ • IOKitBatteryReader, ConnectedDevicesReader, SleepForensicsReader      │ │
│  │ • ChargerFingerprintStore, EnergyMonitor (rusage), ConflictDetector     │ │
│  └─────────────────────────────────────────────────────────────────────────┘ │
└──────────────────────────────────────────────────────────────────────────────┘
```

### Swift Package Targets
- **`CSMCKit`**: Lightweight C + Objective-C bridge for `AppleSMC` (`IOConnectCallStructMethod`), `BBNativeLimit.m` (macOS 27 native charge limit), `libIOReport.dylib` dynamic loader, and `proc_pid_rusage` sampling.
- **`BatteryBulletCore`**: Shared `Codable`/`Sendable` domain contracts (`TelemetryModels`, `PolicyModels`, `IPCModels`, `LongevityModels`, `V2Models`, `LayoutMath`).
- **`BatteryBulletHardware`**: `IOKitBatteryReader`, `SMCSensorReader`, adaptive `SMCHardwareController`, `NativeChargeLimit`, `LocalNativeControl` (rootless macOS 27 fallback), `SMCFanController`, `IOReportPowerReader`, `ConnectedDevicesReader`, per-wake cached `SleepForensicsReader`, `ChargerFingerprintStore`, `EnergyMonitor`, and `ConflictDetector`.
- **`BatteryBulletIPC`**: POSIX `AF_UNIX` client/server (`UnixSocketIPC`), deterministic `ControlEngine` / `DaemonTickScheduler`, `NativeLimitPlanner`, and admin-prompt `DaemonInstaller`.
- **`BatteryBulletDaemon` (`batterybulletd`)**: Adaptive `2s` active / `8s` steady-state hardware control loop, non-blocking macOS 27 native limit confirmation, Cool-Charge fan hysteresis, Low Power Mode automation, sleep hooks, and atomic policy persistence.
- **`BatteryBulletIntelligence`**: `LongevityStore` (30-day JSONL + daily rollups + CSV/JSON export), `LongevityAnalyzer`, `RoutineTrainer` (weekly unplug histograms + `ΔV/ΔI` internal resistance `mΩ`), `AutomationEngine` (charger-bound priority + anti-flap `AutoSwitchCoordinator`), and `URLSchemeRouter`.
- **`BatteryBulletApp`**: Native SwiftUI + AppKit menu bar instrument with dual live-switchable **System Settings** (default) and **Studio Instrument** themes, `PaneDeck` + `PaneScope` + `@Observable` instant pane switching with hidden-pane backing reclamation, AppKit-owned Dashboard `NSWindow` teardown on close, custom path-drawn `LightweightCharts` (zero Swift Charts dependency), Floating Mini-HUD (`⌘⇧B`), and `SmartNotificationManager`.
- **`BatteryBulletCLI` (`bb`)**: Scriptable terminal tool with flush Unicode box tables and `--json`.
- **`BatteryBulletSelfTest` (`bb-test`)**: Self-contained read-only hardware, daemon, native limit, IPC, and intelligence verification suite.

---

## `bb` CLI Reference

Every inspection command supports `--json` for seamless scripting with `jq`, Raycast, or custom monitors.

### Telemetry & Diagnostics
| Command | Description |
| :--- | :--- |
| `bb status [--json]` | Live SoC, exact raw %, Wall/System/Battery watts, temp, active limit, and daemon state |
| `bb rails [--json]` | Live Apple Silicon `CPU / GPU / ANE / DRAM / Other` power rail wattage bars |
| `bb sleep [--json]` | Overnight Vampire-Drain Detective: 24–48h sleep sessions, `% lost`, DarkWakes, wake culprits & active assertions |
| `bb devices [--json]` | Connected Bluetooth & HID accessory batteries (AirPods L/R/Case, Magic Keyboard/Trackpad/Mouse, controllers) |
| `bb chargers [--json] [rename <sig> <name> \| bind <sig> <profile\|none>]` | Saved USB-C power bricks, rated vs. negotiated W, throttled-cable warnings, and Smart Profile binding |
| `bb routine [--json]` | Learned weekly unplug routine, Just-in-Time pre-charge prediction, and pack internal resistance (`mΩ`) |
| `bb pd [--json]` | Connected USB-C adapter specs, negotiated V/A, and full `UsbHvcMenu` PDO rail matrix |
| `bb cells [--json]` | Individual cell voltages (`BC1V`/`BC2V`/`BC3V` in mV) and imbalance (`ΔmV`) balance grade |
| `bb hogs [--json]` | Real-time per-app CPU %, estimated wattage draw, and minutes saved if quit |
| `bb health [--json]` | Longevity Score (`0–100`), Grade (`S`–`C`), thermal/high-SoC stress audit, and cycle projection |
| `bb conflicts [--json]` | Scans for AlDente, BatFi, `batt`, and macOS Optimized Charging / `CHLT` conflicts |
| `bb profiles [list]` | Lists context-aware automation profiles and displays the currently matching profile |

### Hardware Charge, Fan & Power Control
| Command | Description |
| :--- | :--- |
| `bb limit <20-100>` | Sets the hardware charge limit percentage |
| `bb sail <on\|off> [drop]` | Toggles Sailing Mode hysteresis and optional drop band (`1–30`%) |
| `bb heat <on\|off> [maxC] [resumeC]` | Configures Heat Protection cutoff and cooldown resume temperatures (°C) |
| `bb topup [cancel]` | Starts a one-shot Top-Up to 100% (auto-reverts afterward), or cancels an active Top-Up |
| `bb discharge [--to <15-95> \| stop]` | Isolates AC wall power to actively discharge (enforces 15% safety floor), or stops discharging |
| `bb pause` / `bb resume` | Hard-pauses charging in direct wall bypass, or resumes policy enforcement |
| `bb led <auto\|off\|green\|amber\|sync>` | Controls the MagSafe 3 status LED directly or enables state-aware Smart Sync |
| `bb fan <status\|auto\|cool\|rpm <N>>` | Inspects or configures Cool-Charge acoustic fan assist (`F0md`/`F0Tg`) |
| `bb lowpower <status\|on\|off\|auto <pct>>` | Inspects or configures automatic macOS Low Power Mode on battery / AC restore |
| `bb calibrate <start\|cancel\|status>` | Starts, cancels, or inspects the guided 6-stage battery calibration sequence |
| `bb daemon <status\|install\|uninstall>` | Inspects daemon socket/SMC status or invokes LaunchDaemon install/uninstall |
| `bb help` / `bb --version` | Prints full usage guide or version |

### Shortcuts & Raycast Integration
BatteryBullet registers the `batterybullet://` URL scheme (`batterybullet://limit?percent=80`, `batterybullet://topup`, `batterybullet://hud/toggle`, `batterybullet://fan?mode=cool`, `batterybullet://lowpower?auto=true&threshold=30`, `batterybullet://restore`, etc.) and ships ready-to-use Raycast scripts in [`Resources/Shortcuts/`](Resources/Shortcuts/). See [`Resources/Shortcuts/shortcuts-guide.md`](Resources/Shortcuts/shortcuts-guide.md) for all 19+ routes and Apple Shortcuts recipes.

---

## Apple Silicon M1–M5 SMC & Native Limit Matrix

BatteryBullet dynamically probes the host hardware at startup and adapts cleanly across Apple Silicon generations and macOS releases. Multi-byte integers and floats on Apple Silicon are decoded little-endian.

| Subsystem | Key / Interface | Type / Size | Value / Encoding | Supported Generations & Notes |
| :--- | :--- | :---: | :--- | :--- |
| **Native Firmware Limit** | `NativeChargeLimit` (`BBNativeLimit.m`) | System API | `80–100%` (5% steps) | **macOS 27 / M5**: holds limit natively across sleep, reboot & app quit |
| **Charge Inhibit (Tahoe+)** | `CHTE` | `ui32` / 4B | `01 00 00 00` inhibit, `00 00 00 00` allow | Apple Silicon macOS Tahoe+ (probed 1st) |
| **Charge Inhibit (Classic)** | `CH0B`, `CH0C` | `hex_` / 1B | `0x02` inhibit, `0x00` allow | Apple Silicon M1–M4 classic (probed 2nd) |
| **Charge Inhibit (M5 / New)** | `CH0J`, `CHLS` | privileged | Root-gated (`0xe00002c1` if unprivileged) | Apple M5 & newer PMU firmware (probed 3rd/4th) |
| **Active Discharge / Bypass** | `CHIE` | `hex_` / 1B | `0x00` normal, `0x08` disable AC adapter | Modern M2–M5 (`attr=0xd4`, writable); also charge-inhibit fallback |
| **Active Discharge (Classic)** | `CH0I` | `hex_` / 1B | `0x01` isolate AC, `0x00` normal | Classic M1–M2 fallback when `CHIE` unavailable |
| **MagSafe 3 LED** | `ACLC` | `ui8 ` / 1B | `0x00` auto, `0x01` off, `0x03` green, `0x04` amber | All MagSafe 3 Apple Silicon MacBooks (`attr=0xd4`) |
| **Cool-Charge Fan Control** | `F0md`, `F0Tg` | `ui8 `, `flt ` | `F0md`: `0x00` auto / `0x01` manual; `F0Tg`: target RPM | Clamped strictly to `[F0Mn, F0Mx]`; auto-restored on sleep/exit |
| **Fan Telemetry** | `FNum`, `F0Ac`, `F0Mn`, `F0Mx` | `ui8 `, `flt ` | Fan count & live / min / max RPM | Active-cooled MacBook Pro (`0` fans on MacBook Air) |
| **Hardware Limit / Reason** | `CHLT`, `CHNC` | `hex_` / 3B, 8B | `CHLT[0]` = hardware % cap; `CHNC` = NotChargingReason | Verification & conflict detection (`0x01000000` = software inhibit) |
| **Individual Cell Voltages** | `BC1V`, `BC2V`, `BC3V` (`BC4V`) | `ui16` / 2B | Little-endian millivolts; pack bounds `BCMV`/`BCMW` | M1–M5 packs (3-cell or 4-cell auto-detected) |
| **Battery Thermals** | `TB0T`, `TB1T`, `TB2T`, `B0AT` | `flt ` / 4B, `ui16` | `TB*T`: IEEE-754 LE °C; `B0AT`: `0.1 K` | Multi-sensor thermal averaging for Heat Guard & Cool-Charge |
| **Silicon Power Rails** | `libIOReport` (`Energy Model`) + `PDTR`/`PSTR`/`PBAT` | `mJ/uJ/nJ` delta, `flt ` W | `ECPU*`/`PCPU*`/`GPU*`/`ANE*`/`DRAM*` + SMC rails | Unprivileged live SoC rail telemetry with SMC fallback |

---

## Conflict Resolution Guide

Only **one** battery controller should manage charge limits at a time. Competing helpers writing `CHTE`/`CH0B`/`CHIE`/`ACLC` simultaneously can cause charge cycling or stuck MagSafe LEDs. Run `bb conflicts` (or inspect **BatteryBullet Settings… -> General**, or **Dashboard -> System & Daemon** in Studio theme) to audit your Mac.

### AlDente / AlDente Pro
1. Open AlDente, reset its charge limit to **100%**, disable Sailing Mode / Heat Protection, and quit the app.
2. Unload and remove its privileged helper:
   ```bash
   sudo launchctl bootout system /Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist 2>/dev/null || true
   sudo rm -f /Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist \
              /Library/PrivilegedHelperTools/com.apphousekitchen.aldente-pro.helper
   ```

### BatFi
1. Open BatFi -> **Settings** -> turn off **Manage Charging**, quit BatFi, and disable Launch at Login.
2. Remove its helper via BatFi's uninstaller or `sudo launchctl bootout system /Library/LaunchDaemons/software.micropixels.BatFi.Helper.plist`.

### `batt` CLI Daemon
```bash
sudo batt disable
sudo brew services stop batt   # if installed via Homebrew
```

### macOS Native "Optimized Battery Charging"
On macOS 14–26, macOS's built-in ML limiter writes its own firmware cap (`CHLT`) and may pause charging at 80% during a Top-Up:
1. Open **System Settings -> Battery**.
2. Click the **ⓘ** button next to **Battery Health**.
3. Toggle **Optimized Battery Charging** **Off** so BatteryBullet has deterministic control. *(On macOS 27+, BatteryBullet cooperates directly with macOS's Charge Limit service.)*

---

## Privacy & Permissions

- **100% Local & Offline:** Telemetry history (`~/Library/Application Support/BatteryBullet/`), learned routines, charger fingerprints, and CSV/JSON exports stay strictly on your Mac — zero analytics, zero telemetry upload, zero cloud dependencies.
- **Optional Calendar Access (`NSCalendarsFullAccessUsageDescription`):** Used *only* if you enable the **Travel Ready** profile to scan upcoming event titles for travel keywords (`flight`, `airport`, `trip`) and automatically Top-Up before departure.
- **Optional Location Access (`NSLocationWhenInUseUsageDescription`):** Required by macOS solely to read the current Wi-Fi SSID via `CoreWLAN` for optional Wi-Fi location profiles. Coordinates are never read, stored, or transmitted.
- **Security Model:** See [SECURITY.md](SECURITY.md) for details on privilege separation, `getpeereid` IPC authentication, hardware-restore guarantees, and vulnerability reporting.

---

## License

MIT — Copyright © 2026 GOGONUT6543. See [LICENSE](LICENSE).
