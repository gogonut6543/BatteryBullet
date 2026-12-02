#!/usr/bin/env bash
set -euo pipefail

LABEL="com.batterybullet.daemon"
BIN_DEST="/Library/PrivilegedHelperTools/batterybulletd"
PLIST_DEST="/Library/LaunchDaemons/${LABEL}.plist"
SUPPORT_DIR="/Library/Application Support/BatteryBullet"
SOCKET_PATH="/var/run/batterybullet.sock"
LOG_PATH="/var/log/batterybulletd.log"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

find_daemon_binary() {
    if [[ -n "${1:-}" ]]; then
        echo "$1"
        return 0
    fi
    local candidates=(
        "${REPO_ROOT}/Helpers/batterybulletd"
        "${REPO_ROOT}/dist/BatteryBullet.app/Contents/Resources/Helpers/batterybulletd"
        "${REPO_ROOT}/.build/release/batterybulletd"
        "${REPO_ROOT}/.build/debug/batterybulletd"
        "/Applications/BatteryBullet.app/Contents/Resources/Helpers/batterybulletd"
    )
    for c in "${candidates[@]}"; do
        if [[ -x "$c" ]]; then
            echo "$c"
            return 0
        fi
    done
    return 1
}

BIN_SRC="$(find_daemon_binary "${1:-}" || true)"
if [[ -z "${BIN_SRC}" || ! -x "${BIN_SRC}" ]]; then
    echo "Error: Could not find executable batterybulletd binary." >&2
    echo "Usage: sudo $0 [/path/to/batterybulletd]" >&2
    echo "Build first with: swift build -c release --product batterybulletd" >&2
    exit 1
fi

if [[ "${EUID}" -ne 0 ]]; then
    echo "Elevating privileges with sudo to install ${LABEL}..."
    exec sudo "$0" "${BIN_SRC}"
fi

echo "==> Installing BatteryBullet privileged daemon (${LABEL})"
echo "    Source binary: ${BIN_SRC}"

mkdir -p "/Library/PrivilegedHelperTools" "${SUPPORT_DIR}"

# Unload any existing instance cleanly.
launchctl bootout "system/${LABEL}" 2>/dev/null \
    || launchctl bootout system "${PLIST_DEST}" 2>/dev/null \
    || true

rm -f "${SOCKET_PATH}"

install -m 0755 -o root -g wheel "${BIN_SRC}" "${BIN_DEST}"

cat > "${PLIST_DEST}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${BIN_DEST}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ProcessType</key>
    <string>Standard</string>
    <key>ThrottleInterval</key>
    <integer>5</integer>
    <key>StandardOutPath</key>
    <string>${LOG_PATH}</string>
    <key>StandardErrorPath</key>
    <string>${LOG_PATH}</string>
</dict>
</plist>
EOF

chown root:wheel "${PLIST_DEST}"
chmod 0644 "${PLIST_DEST}"
plutil -lint "${PLIST_DEST}" >/dev/null

launchctl enable "system/${LABEL}" 2>/dev/null || true
launchctl bootstrap system "${PLIST_DEST}"
launchctl kickstart -k "system/${LABEL}" 2>/dev/null || true

# Wait briefly for the IPC socket to come online.
for _ in $(seq 1 15); do
    if [[ -S "${SOCKET_PATH}" ]]; then
        break
    fi
    sleep 0.2
done

if [[ -S "${SOCKET_PATH}" ]]; then
    echo "==> Success: ${LABEL} is running and listening on ${SOCKET_PATH}"
else
    echo "==> Installed ${LABEL} (check ${LOG_PATH} if socket does not appear shortly)"
fi
