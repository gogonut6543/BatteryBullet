#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title BatteryBullet Top-Up 100%
# @raycast.mode silent
# @raycast.packageName BatteryBullet

# Optional parameters:
# @raycast.icon ⚡
# @raycast.argument1 { "type": "text", "placeholder": "leave blank to start, or 'cancel'", "optional": true }
# @raycast.description Trigger a one-shot Top-Up to 100% (auto-reverts to your charge limit afterward), or cancel an active Top-Up.

set -euo pipefail

ACTION="${1:-start}"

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

if [[ "$ACTION" == "cancel" || "$ACTION" == "stop" || "$ACTION" == "off" ]]; then
    if BB_BIN="$(find_bb)"; then
        "$BB_BIN" topup cancel
    else
        open "batterybullet://topup/cancel"
    fi
    echo "Top-Up cancelled — returned to active charge limit."
else
    if BB_BIN="$(find_bb)"; then
        "$BB_BIN" topup
    else
        open "batterybullet://topup"
    fi
    echo "Top-Up started — charging to 100%, then auto-reverting."
fi
