#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title BatteryBullet Status
# @raycast.mode fullOutput
# @raycast.packageName BatteryBullet

# Optional parameters:
# @raycast.icon 🔋
# @raycast.description Display live BatteryBullet telemetry (SoC, Wall Bypass watts, temperature, cells, and active charge limit).

set -euo pipefail

find_bb() {
    for candidate in \
        "$(command -v bb 2>/dev/null || true)" \
        "/usr/local/bin/bb" \
        "$HOME/.local/bin/bb" \
        "/Applications/BatteryBullet.app/Contents/MacOS/bb"; do
        if [[ -n "$candidate" && -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

if BB_BIN="$(find_bb)"; then
    exec "$BB_BIN" status
else
    echo "BatteryBullet CLI ('bb') not found."
    echo "Install BatteryBullet via Scripts/install-app.sh or add /usr/local/bin to your PATH."
    exit 1
fi
