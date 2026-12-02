#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title BatteryBullet Set Charge Limit
# @raycast.mode silent
# @raycast.packageName BatteryBullet

# Optional parameters:
# @raycast.icon 🎯
# @raycast.argument1 { "type": "text", "placeholder": "Limit % (20-100)" }
# @raycast.description Set the BatteryBullet hardware charge limit between 20% and 100%.

set -euo pipefail

RAW_LIMIT="${1:-}"
LIMIT="${RAW_LIMIT%%%}"

if [[ ! "$LIMIT" =~ ^[0-9]+$ ]] || (( LIMIT < 20 || LIMIT > 100 )); then
    echo "Invalid charge limit '$RAW_LIMIT'. Please enter a whole number between 20 and 100."
    exit 1
fi

find_bb() {
    for candidate in \
        "$(command -v bb 2>/dev/null || true)" \
        "/opt/homebrew/bin/bb" \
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
    "$BB_BIN" limit "$LIMIT"
else
    open "batterybullet://limit?percent=$LIMIT"
fi

echo "BatteryBullet charge limit set to ${LIMIT}%."
