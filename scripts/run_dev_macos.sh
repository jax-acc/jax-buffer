#!/usr/bin/env bash
set -euo pipefail

# Build and assemble a pure-native macOS `Jax Buffer.app` bundle (zero Flutter runtime).
# Usage:
#   ./scripts/run_dev_macos.sh                # Build, sign, verify, and launch
#   ./scripts/run_dev_macos.sh --build-only   # Build, assemble, sign, and verify without launching
#   ./scripts/run_dev_macos.sh --release      # Build optimized release bundle

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_ONLY=false
CONFIG="debug"
APP_VERSION="${APP_VERSION:-2.1.0}"
APP_BUILD="${APP_BUILD:-3}"

for arg in "$@"; do
  case "$arg" in
    --build-only) BUILD_ONLY=true ;;
    --release) CONFIG="release" ;;
  esac
done

cd "$APP_ROOT"
SIGN_ID="${SIGN_IDENTITY--}"
if [[ "$SIGN_ID" != "-" ]]; then
  if [[ -z "$SIGN_ID" ]] || ! identities="$(security find-identity -v -p codesigning)" ||
     ! awk -v id="$SIGN_ID" '($2 == id || index($0, "\"" id "\"")) { found=1 } END { exit !found }' <<< "$identities"; then
    echo "SIGN_IDENTITY not found in Keychain: $SIGN_ID" >&2
    exit 1
  fi
fi

python3 scripts/check_runtime_assets.py
swift build --scratch-path "${SWIFTPM_SCRATCH_PATH:-$APP_ROOT/.build}" -c "$CONFIG"

BIN_DIR="$(swift build --scratch-path "${SWIFTPM_SCRATCH_PATH:-$APP_ROOT/.build}" -c "$CONFIG" --show-bin-path)"
BIN_PATH="$BIN_DIR/JaxBufferApp"
APP_BUNDLE="${JAX_BUFFER_BUILD_DIR:-$APP_ROOT/build}/$CONFIG/Jax Buffer.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/Jax Buffer"
chmod +x "$MACOS_DIR/Jax Buffer"

"$SCRIPT_DIR/stage_macos_assets.sh" "$RES_DIR"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>Jax Buffer</string>
  <key>CFBundleIdentifier</key>
  <string>top.jaxcn.buffer</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Jax Buffer</string>
  <key>CFBundleDisplayName</key>
  <string>Jax</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${APP_BUILD}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

if ! codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE"; then
  echo "Signing failed for requested identity: $SIGN_ID" >&2
  exit 1
fi
codesign --verify --deep --strict "$APP_BUNDLE"
"$MACOS_DIR/Jax Buffer" --validate-runtime-assets

echo "Built pure native app bundle: $APP_BUNDLE"
du -sh "$APP_BUNDLE"

if [ "$BUILD_ONLY" = false ]; then
  pkill -x "Jax Buffer" || true
  sleep 0.3
  open -n "$APP_BUNDLE"
fi
