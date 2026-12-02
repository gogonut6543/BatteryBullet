#!/usr/bin/env bash
# BatteryBullet GitHub Release Packager
#
# Builds a release dist/BatteryBullet.app via Scripts/bundle.sh --release, then
# creates ready-to-upload GitHub Release artifacts in dist/:
#   1. dist/BatteryBullet-v<version>-arm64.zip  (ditto archive preserving codesign)
#   2. dist/BatteryBullet-v<version>-arm64.dmg  (compressed UDZO DMG with /Applications link)
#   3. dist/SHA256SUMS.txt                      (SHA-256 checksums for verification)
#   4. dist/RELEASE_NOTES.md                    (ready-to-paste GitHub Release notes)
#
# Usage:
#   Scripts/release.sh [--version <x.y.z>] [--scratch-path <dir>] [--skip-build]
#
# Environment variables:
#   SWIFTPM_SCRATCH_PATH   Override SwiftPM scratch/build directory (default: .build)
#   CODESIGN_IDENTITY      Override codesign identity passed through to bundle.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$REPO_ROOT/dist"
INFO_PLIST="$REPO_ROOT/Resources/Info.plist"

SCRATCH_PATH="${SWIFTPM_SCRATCH_PATH:-$REPO_ROOT/.build}"
VERSION_OVERRIDE=""
SKIP_BUILD=false

usage() {
    cat <<'EOF'
Usage: Scripts/release.sh [options]

Options:
  --version <x.y.z>      Override release version (default: CFBundleShortVersionString in Resources/Info.plist)
  --scratch-path <dir>   SwiftPM scratch build directory (or set SWIFTPM_SCRATCH_PATH)
  --skip-build           Skip Scripts/bundle.sh --release and package existing dist/BatteryBullet.app
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version)
            if [[ $# -lt 2 ]]; then
                echo "error: --version requires a version string" >&2
                exit 1
            fi
            VERSION_OVERRIDE="${2#v}"
            shift 2
            ;;
        --version=*)
            VERSION_OVERRIDE="${1#*=}"
            VERSION_OVERRIDE="${VERSION_OVERRIDE#v}"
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
        --skip-build)
            SKIP_BUILD=true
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

PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")"
VERSION="${VERSION_OVERRIDE:-$PLIST_VERSION}"
if [[ -n "$VERSION_OVERRIDE" && "$VERSION_OVERRIDE" != "$PLIST_VERSION" ]]; then
    echo "warning: --version ($VERSION_OVERRIDE) differs from CFBundleShortVersionString ($PLIST_VERSION) in Resources/Info.plist; the bundled app will still report v${PLIST_VERSION}." >&2
fi
APP_BUNDLE="$DIST_DIR/BatteryBullet.app"

if [[ "$SKIP_BUILD" == false ]]; then
    echo "==> [1/5] Building Release BatteryBullet.app (v${VERSION})..."
    SWIFTPM_SCRATCH_PATH="$SCRATCH_PATH" "$SCRIPT_DIR/bundle.sh" --release --scratch-path "$SCRATCH_PATH"
else
    echo "==> [1/5] Skipping build (--skip-build); verifying existing $APP_BUNDLE..."
fi

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "error: expected app bundle at $APP_BUNDLE" >&2
    exit 1
fi

codesign --verify --deep --strict "$APP_BUNDLE"

ARCH="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/BatteryBulletApp" 2>/dev/null | awk '{print $1}')"
ARCH="${ARCH:-$(uname -m)}"

ZIP_NAME="BatteryBullet-v${VERSION}-${ARCH}.zip"
DMG_NAME="BatteryBullet-v${VERSION}-${ARCH}.dmg"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
DMG_PATH="$DIST_DIR/$DMG_NAME"
SHA_PATH="$DIST_DIR/SHA256SUMS.txt"
NOTES_PATH="$DIST_DIR/RELEASE_NOTES.md"

echo "==> [2/5] Creating codesign-preserving ZIP archive ($ZIP_NAME)..."
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "==> [3/5] Creating compressed UDZO DMG image ($DMG_NAME)..."
DMG_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/batterybullet-dmg.XXXXXX")"
cleanup() {
    rm -rf "$DMG_STAGE"
}
trap cleanup EXIT

ditto "$APP_BUNDLE" "$DMG_STAGE/BatteryBullet.app"
ln -s /Applications "$DMG_STAGE/Applications"

rm -f "$DMG_PATH"
hdiutil create \
    -volname "BatteryBullet" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH"

echo "==> [4/5] Computing SHA-256 checksums ($SHA_PATH)..."
(
    cd "$DIST_DIR"
    shasum -a 256 "$ZIP_NAME" "$DMG_NAME" > "$SHA_PATH"
)

ZIP_SHA="$(awk -v f="$ZIP_NAME" '$2 == f {print $1}' "$SHA_PATH")"
DMG_SHA="$(awk -v f="$DMG_NAME" '$2 == f {print $1}' "$SHA_PATH")"
ZIP_SIZE="$(du -sh "$ZIP_PATH" | awk '{print $1}')"
DMG_SIZE="$(du -sh "$DMG_PATH" | awk '{print $1}')"

echo "==> [5/5] Generating release notes ($NOTES_PATH)..."
cat > "$NOTES_PATH" <<EOF
# BatteryBullet v${VERSION}

Native macOS battery longevity, hardware charge control, and live power-telemetry instrument for Apple Silicon Macs (M1–M5).

## Highlights in v${VERSION}

- **Dual Live-Switchable Themes**: Native macOS **System Settings** (default) with authentic Control Center popover and grouped \`NavigationSplitView\`, plus the high-density **Studio Instrument** hardware telemetry console — switchable live anytime without restarting.
- **Ultra-Light Native Engine**: Pure SwiftUI path-drawn \`LightweightCharts\` (zero Swift Charts GPU overhead, ~50 MB lower peak dashboard RAM), \`PaneDeck\` + \`@Observable\` instant pane switching with hidden-pane backing reclamation, and full AppKit \`NSWindow\` teardown on close (0.0% idle CPU).
- **macOS 27 / Apple M5 Native Charge Limiting**: Drives macOS's built-in firmware charge limiter natively (persists across sleep, restarts, and app quit) with non-blocking confirmation and an adaptive \`2s active / 8s steady\` daemon loop alongside adaptive AppleSMC control across M1–M5.
- **Live Apple Silicon Power Rail Breakdown**: Unprivileged real-time \`CPU / GPU / ANE / DRAM / Other\` wattage telemetry via \`IOReport\` Energy Model (also available via \`bb rails\`).
- **Overnight Vampire-Drain Detective (Sleep Forensics)**: Tracks 24–48h sleep sessions, \`% lost asleep\`, DarkWake counts, top wake culprits, and active sleep-blocking power assertions with per-wake log caching (\`bb sleep\`).
- **Cool-Charge Acoustic Fan Curve**: Safe AppleSMC fan assist (\`F0md\`/\`F0Tg\`) during warm or high-wattage charging, with guaranteed automatic fan restore on sleep, exit, or uninstall (\`bb fan\`).
- **Adaptive Routine Trainer & Pack Internal Resistance (\`mΩ\`)**: Learns weekly unplug patterns for Just-in-Time pre-charge recommendations and tracks live pack DC resistance from \`ΔV/ΔI\` load steps (\`bb routine\`).
- **USB-C Charger & Cable Fingerprinting**: Remembers named power bricks, warns on throttled cables, measures adapter efficiency loss, and binds chargers directly to Smart Profiles (\`bb chargers\`).
- **Connected Devices Battery Hub**: Monitors Bluetooth & HID accessory batteries (AirPods L/R/Case, Magic Keyboard/Trackpad/Mouse, controllers) in the menu bar popover and via \`bb devices\`.
- **Floating Telemetry Mini-HUD (\`⌘⇧B\`)**: Always-on-top translucent instrument pill displaying live Wall, System, Battery, CPU/GPU watts, thermals, and fan RPM across all Spaces.
- **True Auto-Switching Smart Profiles & Automatic Low Power Mode**: Anti-flap profile switching with manual slider pin, plus automatic battery Low Power Mode with AC restore (\`bb lowpower\`).
- **Smart Native Notifications & Launch at Login**: Rate-limited macOS alerts for throttled cables, heat guard, runaway energy hogs, travel top-ups, and low accessory batteries, plus \`SMAppService\` login launch.

## Installation

### Option 1 — DMG Installer (Recommended)
1. Download \`${DMG_NAME}\` below and open it.
2. Drag **BatteryBullet.app** into **Applications**.
3. Open **BatteryBullet** from Applications (if macOS warns about an ad-hoc build on first launch, right-click -> **Open**, or run \`xattr -dr com.apple.quarantine /Applications/BatteryBullet.app\`).
4. Optional CLI symlink (Apple Silicon Homebrew \`PATH\` or \`/usr/local/bin\`):
   \`\`\`bash
   # Apple Silicon (Homebrew PATH):
   ln -sf /Applications/BatteryBullet.app/Contents/MacOS/bb /opt/homebrew/bin/bb
   # Or standard /usr/local/bin:
   sudo mkdir -p /usr/local/bin && sudo ln -sf /Applications/BatteryBullet.app/Contents/MacOS/bb /usr/local/bin/bb
   \`\`\`
5. For sub-80% / exact charge limits, Active Discharge, Cool-Charge fan curves, and MagSafe LED sync, open **BatteryBullet Settings… -> General -> Install Privileged Helper…** *(or **Dashboard -> System & Daemon -> Install Privileged Daemon** in Studio Instrument theme)*.

### Option 2 — ZIP Archive
\`\`\`bash
ditto -xk ${ZIP_NAME} /Applications/
ln -sf /Applications/BatteryBullet.app/Contents/MacOS/bb /opt/homebrew/bin/bb 2>/dev/null \\
  || (sudo mkdir -p /usr/local/bin && sudo ln -sf /Applications/BatteryBullet.app/Contents/MacOS/bb /usr/local/bin/bb)
\`\`\`

### Option 3 — Build from Source
\`\`\`bash
git clone https://github.com/gogonut6543/BatteryBullet.git
cd BatteryBullet
Scripts/bundle.sh --release && Scripts/install-app.sh
\`\`\`
*(A ready-to-publish Homebrew Tap Cask template is also included at \`Resources/Homebrew/batterybullet.rb\`.)*

## Checksums (SHA-256)

\`\`\`text
${DMG_SHA}  ${DMG_NAME}
${ZIP_SHA}  ${ZIP_NAME}
\`\`\`

Verify locally with:
\`\`\`bash
shasum -a 256 -c SHA256SUMS.txt
\`\`\`
EOF

echo ""
echo "✔ BatteryBullet v${VERSION} release artifacts ready!"
echo "  ZIP     : $ZIP_PATH ($ZIP_SIZE)"
echo "  DMG     : $DMG_PATH ($DMG_SIZE)"
echo "  SHA256  : $SHA_PATH"
echo "  Notes   : $NOTES_PATH"
echo ""
echo "Homebrew Cask sha256 line for Resources/Homebrew/batterybullet.rb:"
echo "  sha256 \"${DMG_SHA}\""
