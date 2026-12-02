#!/usr/bin/env bash
# BatteryBullet macOS .app Bundle Builder
#
# Compiles BatteryBulletApp, batterybulletd, and bb; generates BatteryBullet.icns;
# assembles dist/BatteryBullet.app; codesigns ad-hoc; and verifies the final bundle.
#
# Usage:
#   Scripts/bundle.sh [--debug | --release] [--scratch-path <dir>] [--output <path.app>] [--preview-icon <path.png>]
#
# Environment variables:
#   SWIFTPM_SCRATCH_PATH   Override SwiftPM scratch/build directory (default: .build)
#   CODESIGN_IDENTITY      Override codesign identity (default: "-" for ad-hoc)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"

BUILD_CONFIG="release"
SCRATCH_PATH="${SWIFTPM_SCRATCH_PATH:-$REPO_ROOT/.build}"
APP_BUNDLE="$REPO_ROOT/dist/BatteryBullet.app"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
PREVIEW_ICON_PATH=""

usage() {
    cat <<'EOF'
Usage: Scripts/bundle.sh [options]

Options:
  --debug                   Build debug configuration
  --release                 Build release configuration (default)
  --scratch-path <dir>      SwiftPM scratch build directory (or set SWIFTPM_SCRATCH_PATH)
  --output <path.app>       Output .app bundle path (default: dist/BatteryBullet.app)
  --preview-icon <path.png> Also write a 1024x1024 PNG preview of the generated app icon
  -h, --help                Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --debug)
            BUILD_CONFIG="debug"
            shift
            ;;
        --release)
            BUILD_CONFIG="release"
            shift
            ;;
        --scratch-path)
            if [[ $# -lt 2 ]]; then
                echo "error: --scratch-path requires a directory argument" >&2
                exit 1
            fi
            SCRATCH_PATH="$2"
            shift 2
            ;;
        --scratch-path=*)
            SCRATCH_PATH="${1#*=}"
            shift
            ;;
        --output)
            if [[ $# -lt 2 ]]; then
                echo "error: --output requires a path argument" >&2
                exit 1
            fi
            APP_BUNDLE="$2"
            shift 2
            ;;
        --output=*)
            APP_BUNDLE="${1#*=}"
            shift
            ;;
        --preview-icon)
            if [[ $# -lt 2 ]]; then
                echo "error: --preview-icon requires a path argument" >&2
                exit 1
            fi
            PREVIEW_ICON_PATH="$2"
            shift 2
            ;;
        --preview-icon=*)
            PREVIEW_ICON_PATH="${1#*=}"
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

INFO_PLIST_SRC="$REPO_ROOT/Resources/Info.plist"
DAEMON_PLIST_SRC="$REPO_ROOT/Resources/com.batterybullet.daemon.plist"
ICON_GENERATOR="$REPO_ROOT/Resources/generate_icon.swift"

echo "==> [1/6] Validating plist resources..."
plutil -lint "$INFO_PLIST_SRC"
plutil -lint "$DAEMON_PLIST_SRC"

echo "==> [2/6] Building Swift targets ($BUILD_CONFIG, scratch: $SCRATCH_PATH)..."
cd "$REPO_ROOT"
SWIFT_BUILD_FLAGS=(-c "$BUILD_CONFIG" --scratch-path "$SCRATCH_PATH")
if [[ "$BUILD_CONFIG" == "release" ]]; then
    # Remap Sources/ to a clean absolute placeholder without breaking .build/ModuleCache/*.pcm
    # lookup during linking (remapping REPO_ROOT or SCRATCH_PATH causes ld *.pcm warnings);
    # strip -S below removes all remaining STABS/N_OSO/N_AST debug paths from release binaries.
    SWIFT_BUILD_FLAGS+=(
        -Xswiftc -debug-prefix-map -Xswiftc "${REPO_ROOT}/Sources=/BatteryBullet/Sources"
        -Xswiftc -file-prefix-map -Xswiftc "${REPO_ROOT}/Sources=/BatteryBullet/Sources"
        -Xcc "-fdebug-prefix-map=${REPO_ROOT}/Sources=/BatteryBullet/Sources"
        -Xcc "-ffile-prefix-map=${REPO_ROOT}/Sources=/BatteryBullet/Sources"
    )
fi

swift build "${SWIFT_BUILD_FLAGS[@]}" --product BatteryBulletApp
swift build "${SWIFT_BUILD_FLAGS[@]}" --product batterybulletd
swift build "${SWIFT_BUILD_FLAGS[@]}" --product bb

BIN_DIR="$(swift build "${SWIFT_BUILD_FLAGS[@]}" --show-bin-path)"
APP_BIN="$BIN_DIR/BatteryBulletApp"
DAEMON_BIN="$BIN_DIR/batterybulletd"
CLI_BIN="$BIN_DIR/bb"

for bin in "$APP_BIN" "$DAEMON_BIN" "$CLI_BIN"; do
    if [[ ! -x "$bin" ]]; then
        echo "error: expected built binary not found or not executable: $bin" >&2
        exit 1
    fi
done

echo "==> [3/6] Generating BatteryBullet.icns..."
ICNS_BUILD_PATH="$SCRATCH_PATH/BatteryBullet.icns"
mkdir -p "$(dirname "$ICNS_BUILD_PATH")"
ICON_ARGS=(--output "$ICNS_BUILD_PATH")
if [[ -n "$PREVIEW_ICON_PATH" ]]; then
    ICON_ARGS+=(--preview-png "$PREVIEW_ICON_PATH")
fi
swift "$ICON_GENERATOR" "${ICON_ARGS[@]}"

if [[ ! -s "$ICNS_BUILD_PATH" ]]; then
    echo "error: failed to generate BatteryBullet.icns at $ICNS_BUILD_PATH" >&2
    exit 1
fi

echo "==> [4/6] Assembling $APP_BUNDLE..."
mkdir -p "$(dirname "$APP_BUNDLE")"
rm -rf "$APP_BUNDLE"

CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
HELPERS_DIR="$RESOURCES_DIR/Helpers"
SCRIPTS_DIR="$RESOURCES_DIR/Scripts"

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$HELPERS_DIR" "$SCRIPTS_DIR"

# Core executables
cp "$APP_BIN" "$MACOS_DIR/BatteryBulletApp"
cp "$CLI_BIN" "$MACOS_DIR/bb"
cp "$DAEMON_BIN" "$HELPERS_DIR/batterybulletd"
chmod 755 "$MACOS_DIR/BatteryBulletApp" "$MACOS_DIR/bb" "$HELPERS_DIR/batterybulletd"

# Strip STABS / debug map entries from release binaries so local build paths never ship
if [[ "$BUILD_CONFIG" == "release" ]]; then
    echo "==>     Stripping debug symbols from release binaries..."
    strip -S "$MACOS_DIR/BatteryBulletApp" "$MACOS_DIR/bb" "$HELPERS_DIR/batterybulletd"
fi

# Metadata & resources
cp "$INFO_PLIST_SRC" "$CONTENTS_DIR/Info.plist"
cp "$ICNS_BUILD_PATH" "$RESOURCES_DIR/BatteryBullet.icns"
cp "$DAEMON_PLIST_SRC" "$RESOURCES_DIR/com.batterybullet.daemon.plist"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

# Optional daemon lifecycle scripts (if present)
for helper_script in install-daemon.sh uninstall-daemon.sh; do
    if [[ -f "$REPO_ROOT/Scripts/$helper_script" ]]; then
        cp "$REPO_ROOT/Scripts/$helper_script" "$SCRIPTS_DIR/$helper_script"
        chmod 755 "$SCRIPTS_DIR/$helper_script"
    fi
done

# Raycast / Shortcuts templates (if present)
if [[ -d "$REPO_ROOT/Resources/Shortcuts" ]]; then
    mkdir -p "$SCRIPTS_DIR/Shortcuts"
    cp -R "$REPO_ROOT/Resources/Shortcuts/." "$SCRIPTS_DIR/Shortcuts/"
    find "$SCRIPTS_DIR/Shortcuts" -type f -name '*.sh' -exec chmod 755 {} +
fi

echo "==> [5/6] Codesigning bundle (identity: $CODESIGN_IDENTITY)..."
# Sign embedded helper binaries first, then deep-sign the full app bundle
codesign --force --sign "$CODESIGN_IDENTITY" "$HELPERS_DIR/batterybulletd"
codesign --force --sign "$CODESIGN_IDENTITY" "$MACOS_DIR/bb"
codesign --force --deep --sign "$CODESIGN_IDENTITY" "$APP_BUNDLE"

echo "==> [6/6] Verifying bundle integrity & codesign..."
plutil -lint "$CONTENTS_DIR/Info.plist"
plutil -lint "$RESOURCES_DIR/com.batterybullet.daemon.plist"
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

if [[ "$BUILD_CONFIG" == "release" && -n "${HOME:-}" && "$HOME" != "/" && ${#HOME} -gt 5 ]]; then
    for bin in "$MACOS_DIR/BatteryBulletApp" "$MACOS_DIR/bb" "$HELPERS_DIR/batterybulletd"; do
        if LC_ALL=C grep -aFq "$HOME" "$bin"; then
            echo "error: release binary still contains local home path ($HOME): $bin" >&2
            exit 1
        fi
    done
fi

BUNDLE_SIZE="$(du -sh "$APP_BUNDLE" | awk '{print $1}')"
ARCHS="$(lipo -archs "$MACOS_DIR/BatteryBulletApp" 2>/dev/null || uname -m)"

echo ""
echo "✔ BatteryBullet bundle ready!"
echo "  Bundle : $APP_BUNDLE ($BUNDLE_SIZE, $BUILD_CONFIG, $ARCHS)"
echo "  Daemon : $HELPERS_DIR/batterybulletd"
echo "  CLI    : $MACOS_DIR/bb"
echo "  Icon   : $RESOURCES_DIR/BatteryBullet.icns"
echo ""
echo "Next step: run Scripts/install-app.sh to install to /Applications and symlink 'bb'."
