# BatteryBullet — Apple Shortcuts, URL Scheme & Raycast Guide

BatteryBullet v2.0 exposes two first-class automation surfaces:
1. **`batterybullet://` URL Scheme** — zero-config deep links handled directly by `BatteryBullet.app` (ideal for Apple Shortcuts, Focus Mode automations, Stream Deck, Alfred, and Raycast).
2. **`bb` CLI** — fast native Swift command-line tool with ANSI instrument tables and `--json` output (ideal for shell scripts, Raycast Script Commands, Hammerspoon, and `launchd`).

---

## 1. `batterybullet://` URL Scheme Reference

Every URL below can be triggered via `open "batterybullet://..."` in Terminal or the **Open URLs** action in Apple Shortcuts.

| Action | URL | Description |
| :--- | :--- | :--- |
| **Set Charge Limit** | `batterybullet://limit?percent=80` | Sets the hardware charge cap (`percent` clamped to `20`–`100`). |
| **Configure Sailing Mode** | `batterybullet://sail?enabled=true&drop=5` | Enables/disables Sailing Mode hysteresis and sets drop band (`1`–`30`%). |
| **Disable Sailing Mode** | `batterybullet://sail?enabled=false` | Disables Sailing Mode (holds tightly at charge limit). |
| **Configure Heat Protection** | `batterybullet://heat?enabled=true&max=36&resume=32` | Enables/disables Heat Protection with cutoff and cooldown temperatures (°C). |
| **Start One-Shot Top-Up** | `batterybullet://topup` | Charges to 100% once (respecting Heat Protection), then auto-reverts to your charge limit. |
| **Cancel Top-Up** | `batterybullet://topup/cancel` | Cancels an active Top-Up and returns immediately to your charge limit. |
| **Active Discharge** | `batterybullet://discharge?to=50` | Isolates wall adapter to discharge down to `to`% (enforces a hard **15% safety floor**). |
| **Discharge to Limit** | `batterybullet://discharge` | Isolates wall adapter until the battery drops to your current `chargeLimit`. |
| **Stop Discharge** | `batterybullet://discharge/stop` | Immediately reconnects wall power and ends Active Discharge. |
| **Manual Pause** | `batterybullet://pause` | Hard-inhibits battery charging while running directly on wall power. |
| **Resume Policy** | `batterybullet://resume` | Clears manual pause and resumes normal policy enforcement. |
| **MagSafe LED Control** | `batterybullet://led?mode=sync` | Sets MagSafe LED mode: `auto`, `off`, `green`, `amber`, or `sync`. |
| **Floating HUD Control** | `batterybullet://hud/toggle` (`hud/show`, `hud/hide`) | Shows, hides, or toggles the translucent floating Telemetry Mini-HUD (`⌘⇧B`). |
| **Open Settings / Dashboard** | `batterybullet://dashboard` | Opens and focuses the BatteryBullet Settings / Instrument Dashboard window. |
| **Cool-Charge Fan Control** | `batterybullet://fan?mode=cool` / `batterybullet://fan?mode=auto` / `batterybullet://fan?mode=rpm&rpm=3600` | Enables Cool-Charge acoustic fan assist, sets a specific RPM target (`1500`–`6500`), or restores automatic macOS fan control. |
| **Auto Low Power Mode** | `batterybullet://lowpower?auto=true&threshold=30` | Enables automatic Low Power Mode on battery at the given threshold (or `auto=false`). |
| **Start Calibration** | `batterybullet://calibrate/start` | Starts the guided 6-stage battery calibration workflow. |
| **Cancel Calibration** | `batterybullet://calibrate/cancel` | Aborts calibration safely and restores your active charge policy. |
| **Restore Defaults** | `batterybullet://restore` | Resets active policy, stops discharge/calibration, and restores normal macOS charging & auto fan control. |

---

## 2. Apple Shortcuts Recipes

### Pre-Trip 100% Top-Up
1. Open **Shortcuts.app** and create a new shortcut named **Top Up Mac**.
2. Add the **URL** action set to `batterybullet://topup`.
3. Add **Open URLs**.
4. Pin to Menu Bar, assign a global keyboard shortcut, or run via Spotlight.

### Focus Mode Desk Cap (75% + 5% Sailing + Cool-Charge Fan)
1. Create a shortcut named **Studio Desk Mode**.
2. Add **URL**: `batterybullet://limit?percent=75` -> **Open URLs**.
3. Add **URL**: `batterybullet://sail?enabled=true&drop=5` -> **Open URLs**.
4. Add **URL**: `batterybullet://fan?mode=cool` -> **Open URLs**.

### Toggle Floating Telemetry HUD
1. Create a shortcut named **Toggle Power HUD**.
2. Add **URL**: `batterybullet://hud/toggle` -> **Open URLs**.
3. You can also press **`⌘⇧B`** globally anywhere in macOS while BatteryBullet is running.

### Quick Telemetry Notification (using `bb`)
1. Create a shortcut named **Battery Telemetry**.
2. Add **Run Shell Script** (`/bin/zsh`):
   ```zsh
   export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
   bb status
   ```
3. Add **Show Result** (or **Show Notification**) wired to the Shell Script output.

---

## 3. Raycast Script Commands Setup

Ready-to-use Raycast scripts are bundled in `Resources/Shortcuts/` (and inside `/Applications/BatteryBullet.app/Contents/Resources/Scripts/Shortcuts/`):

- **`batterybullet-status.sh`** — Displays live SoC, wall bypass wattage, temperature, cell balance, and active limit (`fullOutput`).
- **`batterybullet-topup.sh`** — One-shot Top-Up to 100% (or pass `cancel` as the optional argument to stop).
- **`batterybullet-limit.sh`** — Prompts for a target percentage (`20`–`100`) and updates the hardware charge limit immediately.

### Adding to Raycast
1. Open **Raycast Settings** -> **Extensions** -> **Script Commands**.
2. Click **Add Directories** and select either:
   - Your repo's `Resources/Shortcuts/` folder, or
   - `/Applications/BatteryBullet.app/Contents/Resources/Scripts/Shortcuts/` (after installing BatteryBullet).
3. Ensure scripts are executable (`chmod +x *.sh`). They will appear immediately in Raycast search under **BatteryBullet**.

---

## 4. `bb` CLI Complete Command Reference

All inspection commands support `--json` for scripting with `jq` or Python.

### Telemetry & Diagnostics
```bash
bb status [--json]                       # Live SoC, wall/system/battery watts, temp, limit, daemon state
bb rails [--json]                        # Live Apple Silicon CPU / GPU / ANE / DRAM / Other watt breakdown
bb sleep [--json]                        # Overnight Vampire-Drain Detective: sleep sessions, DarkWakes, assertions
bb devices [--json]                      # Connected Bluetooth & HID peripheral batteries (AirPods, Magic accessories)
bb chargers [--json] [rename <sig> <name> | bind <sig> <profile|none>] # Named USB-C bricks, cable health & profile binding
bb routine [--json]                      # Learned unplug routine, Just-in-Time pre-charge window, internal resistance (mΩ)
bb pd [--json]                           # Negotiated USB-C Power Delivery voltage/current + full PDO rail matrix
bb cells [--json]                        # Individual cell voltages (BC1V/BC2V/BC3V mV) + pack delta (ΔmV) grade
bb hogs [--json]                         # Live per-app CPU & estimated Wattage hogs + est. battery minutes saved
bb health [--json]                       # Longevity Score (0-100), Grade (S–C), stress breakdown, cycle projection
bb conflicts [--json]                    # Detect competing controllers (AlDente, BatFi, batt, macOS Optimized Charging)
bb profiles [list]                       # Show configured context-aware automation profiles and active match status
```

### Hardware Charge, Fan & Power Control
```bash
bb limit <20-100>                        # Set hardware charge limit percentage
bb sail <on|off> [drop]                  # Toggle Sailing Mode and optional drop hysteresis (1-30%)
bb heat <on|off> [maxC] [resumeC]        # Toggle Heat Protection with cutoff & cooldown thresholds (°C)
bb topup [cancel]                        # Start or cancel one-shot Top-Up to 100%
bb discharge [--to <15-95> | stop]       # Start active wall-isolation discharge (15% safety floor) or stop
bb pause                                 # Hard-pause charging (direct wall bypass)
bb resume                                # Resume active charge policy
bb led <auto|off|green|amber|sync>       # Control MagSafe 3 LED color / Smart Sync
bb fan <status|auto|cool|rpm <N>>        # Inspect or configure Cool-Charge acoustic fan control (F0md/F0Tg)
bb lowpower <status|on|off|auto <pct>>   # Inspect or configure automatic macOS Low Power Mode
bb calibrate <start|cancel|status>       # Control or inspect guided 6-stage battery calibration
```

### Daemon & Meta
```bash
bb daemon <status|install|uninstall>     # Inspect or install/uninstall privileged LaunchDaemon
bb help                                  # Show full usage reference
bb --version                             # Print BatteryBullet CLI version
```

### Scripting Examples (`jq`)
```bash
# One-line status summary
bb status --json | jq -r '"SoC: \(.stateOfCharge)% | Wall: \(.powerFlow.wallInputWatts)W | Temp: \(.thermals.batteryTempC)°C"'

# Inspect live Apple Silicon CPU vs GPU wattage split
bb rails --json | jq -r '"CPU: \(.cpuWatts)W | GPU: \(.gpuWatts)W | ANE: \(.aneWatts)W | DRAM: \(.dramWatts)W"'

# Check overnight sleep drain and DarkWake count
bb sleep --json | jq -r '"24h Sleep Drain: \(.totalPercentLostAsleep24h)% | DarkWakes: \(.totalDarkWakes24h)"'
```
