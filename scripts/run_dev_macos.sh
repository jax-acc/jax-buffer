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
APP_VERSION="${APP_VERSION:-2.0.0}"
APP_BUILD="${APP_BUILD:-2}"

for arg in "$@"; do
  case "$arg" in
    --build-only) BUILD_ONLY=true ;;
    --release) CONFIG="release" ;;
  esac
done

cd "$APP_ROOT"
python3 scripts/check_runtime_assets.py
swift build -c "$CONFIG"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN_PATH="$BIN_DIR/JaxBufferApp"
APP_BUNDLE="$APP_ROOT/build/$CONFIG/Jax Buffer.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/Jax Buffer"
chmod +x "$MACOS_DIR/Jax Buffer"

# Install the canonical opening, theme resources, and native macOS AppIcon / Menu Bar icons.
cp -R "$APP_ROOT/Sources/JaxBufferApp/Resources/BuiltInPacks" "$RES_DIR/"
cp -R "$APP_ROOT/Sources/JaxBufferApp/Resources/PluginPacks" "$RES_DIR/"
cp -R "$APP_ROOT/Sources/JaxBufferApp/Resources/AppIcons" "$RES_DIR/"
cp "$APP_ROOT/Sources/JaxBufferApp/Resources/AppIcons/AppIcon.icns" "$RES_DIR/AppIcon.icns"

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

SIGN_ID="${SIGN_IDENTITY:--}"
if [ "$SIGN_ID" != "-" ] && security find-identity -v -p codesigning | grep -Fq "$SIGN_ID"; then
  codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE"
else
  codesign --force --deep --sign - "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Built pure native app bundle: $APP_BUNDLE"
du -sh "$APP_BUNDLE"

if [ "$BUILD_ONLY" = false ]; then
  pkill -x "Jax Buffer" || true
  sleep 0.3
  open -n "$APP_BUNDLE"
fi
