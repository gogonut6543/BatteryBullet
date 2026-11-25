#!/usr/bin/env bash
set -euo pipefail

LABEL="com.batterybullet.daemon"
BIN_DEST="/Library/PrivilegedHelperTools/batterybulletd"
PLIST_DEST="/Library/LaunchDaemons/${LABEL}.plist"
SUPPORT_DIR="/Library/Application Support/BatteryBullet"
SOCKET_PATH="/var/run/batterybullet.sock"
LOG_PATH="/var/log/batterybulletd.log"

PURGE=0
for arg in "$@"; do
    case "$arg" in
        --purge) PURGE=1 ;;
        -h|--help)
            echo "Usage: sudo $0 [--purge]"
            echo "  Unloads batterybulletd, restores normal macOS charging, and removes LaunchDaemon files."
            echo "  --purge   Also remove persisted policy and daemon logs."
            exit 0
            ;;
    esac
done

if [[ "${EUID}" -ne 0 ]]; then
    echo "Elevating privileges with sudo to uninstall ${LABEL}..."
    exec sudo "$0" "$@"
fi

echo "==> Stopping ${LABEL} and restoring normal macOS charging..."

# Stop LaunchDaemon first so it cannot re-apply charge inhibit after hardware restore.
launchctl bootout "system/${LABEL}" 2>/dev/null \
    || launchctl bootout system "${PLIST_DEST}" 2>/dev/null \
    || true

# Always restore normal SMC charging, re-enable AC adapter, and reset MagSafe LED to auto.
if [[ -x "${BIN_DEST}" ]]; then
    "${BIN_DEST}" --restore-hardware || true
fi

rm -f "${PLIST_DEST}" "${BIN_DEST}" "${SOCKET_PATH}"

if [[ "${PURGE}" -eq 1 ]]; then
    rm -rf "${SUPPORT_DIR}" "${LOG_PATH}"
    echo "==> Removed persisted policy and log files (--purge)."
fi

echo "==> Uninstalled ${LABEL}. Normal macOS charging has been restored."
