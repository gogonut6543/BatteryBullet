# BatteryBullet — Apple Shortcuts, URL Scheme & Raycast Guide

BatteryBullet exposes two first-class automation surfaces:
1. **`batterybullet://` URL Scheme** — zero-config deep links handled directly by `BatteryBullet.app` (ideal for Apple Shortcuts, Focus Mode automations, Stream Deck, Alfred, and Raycast).
2. **`bb` CLI** — fast native Swift command-line tool with ANSI tables and `--json` output (ideal for shell scripts, Raycast Script Commands, Hammerspoon, and cron/launchd).

---

## 1. `batterybullet://` URL Scheme Reference

Every URL below can be triggered via `open "batterybullet://..."` in Terminal or the **Open URLs** action in Apple Shortcuts.

| Action | URL | Description |
| :--- | :--- | :--- |
| **Set Charge Limit** | `batterybullet://limit?percent=80` | Sets the hardware charge cap (`percent` clamped to `20`–`100`). |
| **Configure Sailing Mode** | `batterybullet://sail?enabled=true&drop=5` | Enables/disables Sailing Mode hysteresis and sets drop band (`1`–`30`%). |
| **Disable Sailing Mode** | `batterybullet://sail?enabled=false` | Disables Sailing Mode (holds tightly at charge limit). |
| **Start One-Shot Top-Up** | `batterybullet://topup` | Charges to 100% once (respecting Heat Protection), then auto-reverts to your charge limit. |
| **Cancel Top-Up** | `batterybullet://topup/cancel` | Cancels an active Top-Up and returns immediately to your charge limit. |
| **Active Discharge** | `batterybullet://discharge?to=50` | Isolates wall adapter to discharge down to `to`% (enforces a hard **15% safety floor**). |
| **Discharge to Limit** | `batterybullet://discharge` | Isolates wall adapter until the battery drops to your current `chargeLimit`. |
| **Stop Discharge** | `batterybullet://discharge/stop` | Immediately reconnects wall power and ends Active Discharge. |
| **Manual Pause** | `batterybullet://pause` | Hard-inhibits battery charging while running directly on wall power. |
| **Resume Policy** | `batterybullet://resume` | Clears manual pause and resumes normal policy enforcement. |
| **MagSafe LED Control** | `batterybullet://led?mode=sync` | Sets MagSafe LED mode: `auto`, `off`, `green`, `amber`, or `sync`. |
| **Start Calibration** | `batterybullet://calibrate/start` | Starts the guided 6-stage battery calibration workflow. |
| **Cancel Calibration** | `batterybullet://calibrate/cancel` | Aborts calibration safely and restores your active charge policy. |

---

## 2. Apple Shortcuts Recipes

### Pre-Trip 100% Top-Up
1. Open **Shortcuts.app** and create a new shortcut named **Top Up Mac**.
2. Add the **URL** action set to `batterybullet://topup`.
3. Add **Open URLs**.
4. Pin to Menu Bar, assign a global keyboard shortcut, or run via Spotlight.

### Focus Mode Desk Cap (75% + 5% Sailing)
1. Create a shortcut named **Desk Battery Mode**.
2. Add **URL**: `batterybullet://limit?percent=75` -> **Open URLs**.
3. Add **URL**: `batterybullet://sail?enabled=true&drop=5` -> **Open URLs**.
4. Optionally set MagSafe LED to Smart Sync: `batterybullet://led?mode=sync`.

### Quick Telemetry Notification (using `bb`)
1. Create a shortcut named **Battery Telemetry**.
2. Add **Run Shell Script** (`/bin/zsh`):
   ```zsh
   /usr/local/bin/bb status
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
   - `/Applications/BatteryBullet.app/Contents/Resources/Scripts/Shortcuts/` (after running `Scripts/install-app.sh`).
3. Ensure scripts are executable (`chmod +x *.sh`). They will appear immediately in Raycast search under **BatteryBullet**.

---

## 4. `bb` CLI Complete Command Reference

All inspection commands support `--json` for scripting with `jq` or Python.

### Telemetry & Inspection
```bash
bb status [--json]      # Full live telemetry: SoC, wall/system/battery watts, temp, limit, daemon state
bb pd [--json]          # Negotiated USB-C Power Delivery voltage/current + full PDO rail matrix
bb cells [--json]       # Individual cell voltages (BC1V/BC2V/BC3V mV) + pack delta (ΔmV) balance grade
bb hogs [--json]        # Live per-app CPU & estimated Wattage hogs + est. battery minutes saved if quit
bb health [--json]      # Longevity Score (0-100), Grade (S–C), stress breakdown, cycle-to-80% projection
bb conflicts [--json]   # Detect competing controllers (AlDente, BatFi, batt, macOS Optimized Charging)
bb profiles [list]      # Show configured context-aware automation profiles and active match status
```

### Hardware Charge Control (via `batterybulletd`)
```bash
bb limit <20-100>                  # Set hardware charge limit percentage
bb sail <on|off> [drop]            # Toggle Sailing Mode and optional drop hysteresis (1-30%)
bb heat <on|off> [maxC] [resumeC]  # Toggle Heat Protection with cutoff & cooldown thresholds (°C)
bb topup [cancel]                  # Start or cancel one-shot Top-Up to 100%
bb discharge [--to <15-95> | stop] # Start active wall-isolation discharge (15% safety floor) or stop
bb pause                           # Hard-pause charging (direct wall bypass)
bb resume                          # Resume active charge policy
bb led <auto|off|green|amber|sync> # Control MagSafe 3 LED color / Smart Sync
bb calibrate <start|cancel|status> # Control or inspect guided 6-stage battery calibration
```

### Daemon & Meta
```bash
bb daemon <status|install|uninstall>  # Inspect or install/uninstall privileged LaunchDaemon
bb help                               # Show full usage reference
bb --version                          # Print BatteryBullet CLI version
```

### Scripting Example (`jq`)
```bash
# Print live wall input watts and cell voltage imbalance in one line
bb status --json | jq -r '"SoC: \(.stateOfCharge)% | Wall: \(.powerFlow.wallInputWatts)W | Temp: \(.thermals.batteryTempC)°C"'
```
