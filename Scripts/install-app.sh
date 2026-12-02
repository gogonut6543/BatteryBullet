#!/usr/bin/env bash
# BatteryBullet macOS App & CLI Installer
#
# Installs dist/BatteryBullet.app into /Applications/BatteryBullet.app and symlinks
# the 'bb' CLI binary to /usr/local/bin/bb (or ~/.local/bin/bb if not writable).
#
# Usage:
#   Scripts/install-app.sh [--build] [--source <path/to/BatteryBullet.app>]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

SOURCE_APP="$REPO_ROOT/dist/BatteryBullet.app"
DEST_APP="/Applications/BatteryBullet.app"
BUILD_FIRST=false

usage() {
    cat <<'EOF'
Usage: Scripts/install-app.sh [options]

Options:
  --build                 Run Scripts/bundle.sh --release before installing
  --source <path.app>     Install from a specific .app bundle path (default: dist/BatteryBullet.app)
  -h, --help              Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --build)
            BUILD_FIRST=true
            shift
            ;;
        --source)
            if [[ $# -lt 2 ]]; then
                echo "error: --source requires a path argument" >&2
                exit 1
            fi
            SOURCE_APP="$2"
            shift 2
            ;;
        --source=*)
            SOURCE_APP="${1#*=}"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown option '$1'" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ "$BUILD_FIRST" == true ]]; then
    "$SCRIPT_DIR/bundle.sh" --release
fi

if [[ ! -d "$SOURCE_APP" ]]; then
    echo "error: app bundle not found at $SOURCE_APP" >&2
    echo "Build it first with: Scripts/bundle.sh --release" >&2
    exit 1
fi

echo "==> Verifying source bundle before installation..."
codesign --verify --deep --strict "$SOURCE_APP"

# Gracefully close an existing instance if running
if pgrep -x "BatteryBulletApp" >/dev/null 2>&1; then
    echo "==> Stopping running BatteryBullet instance..."
    osascript -e 'tell application "BatteryBullet" to quit' >/dev/null 2>&1 || pkill -x "BatteryBulletApp" || true
    sleep 1
fi

echo "==> Installing BatteryBullet.app to $DEST_APP..."
if [[ -w "/Applications" ]] && [[ ! -e "$DEST_APP" || -w "$DEST_APP" ]]; then
    rm -rf "$DEST_APP"
    ditto "$SOURCE_APP" "$DEST_APP"
else
    echo "    (Requesting administrator privileges to write to /Applications)"
    sudo rm -rf "$DEST_APP"
    sudo ditto "$SOURCE_APP" "$DEST_APP"
fi

# Symlink bb CLI into /opt/homebrew/bin/bb or /usr/local/bin/bb if writable, otherwise ~/.local/bin/bb
BB_TARGET="$DEST_APP/Contents/MacOS/bb"
CLI_LINK_PATH=""
PATH_HINT=""

if [[ -d "/opt/homebrew/bin" && -w "/opt/homebrew/bin" ]]; then
    ln -sf "$BB_TARGET" "/opt/homebrew/bin/bb"
    CLI_LINK_PATH="/opt/homebrew/bin/bb"
elif [[ -d "/usr/local/bin" && -w "/usr/local/bin" ]]; then
    ln -sf "$BB_TARGET" "/usr/local/bin/bb"
    CLI_LINK_PATH="/usr/local/bin/bb"
elif [[ ! -e "/usr/local/bin" && -w "/usr/local" ]]; then
    mkdir -p "/usr/local/bin"
    ln -sf "$BB_TARGET" "/usr/local/bin/bb"
    CLI_LINK_PATH="/usr/local/bin/bb"
else
    LOCAL_BIN="$HOME/.local/bin"
    mkdir -p "$LOCAL_BIN"
    ln -sf "$BB_TARGET" "$LOCAL_BIN/bb"
    CLI_LINK_PATH="$LOCAL_BIN/bb"
    if [[ ":$PATH:" != *":$LOCAL_BIN:"* ]]; then
        PATH_HINT="Add '$LOCAL_BIN' to your PATH (e.g., export PATH=\"\$HOME/.local/bin:\$PATH\" in ~/.zshrc)."
    fi
fi

echo ""
echo "✔ BatteryBullet installed successfully!"
echo "  App : $DEST_APP"
echo "  CLI : $CLI_LINK_PATH -> $BB_TARGET"
if [[ -n "$PATH_HINT" ]]; then
    echo "  Note: $PATH_HINT"
fi
echo ""
echo "Next steps:"
echo "  1. Launch BatteryBullet:"
echo "       open /Applications/BatteryBullet.app"
echo "  2. Install the privileged SMC helper daemon (for sub-80% / exact limits, Active Discharge, Cool-Charge fans & MagSafe LED):"
echo "       • System Settings theme (default): BatteryBullet Settings… -> General -> Install Privileged Helper…"
echo "       • Studio Instrument theme:         Dashboard -> System & Daemon -> Install Privileged Daemon"
echo "       • Or via Terminal:                 sudo \"$REPO_ROOT/Scripts/install-daemon.sh\""
echo "  3. Verify live hardware telemetry from Terminal:"
echo "       bb status"
echo "  4. Check for conflicting battery managers (AlDente, BatFi, batt, macOS Optimized Charging):"
echo "       bb conflicts"
