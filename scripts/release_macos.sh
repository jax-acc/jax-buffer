#!/usr/bin/env bash
# ==============================================================================
# Jax Buffer — Pure-Native SwiftPM macOS Release Build,
#                 Developer ID Hardened Runtime Signing, DMG Packaging,
#                 Apple Notarization & Gatekeeper Verification
#
# Zero hardcoded secrets:
#   - Auto-detects `Developer ID Application` certificate from macOS Keychain
#   - Uses `xcrun notarytool` Keychain profile (default: "jax-notary")
#
# Usage:
#   ./scripts/release_macos.sh [options]
#
# Options:
#   --version <X.Y.Z>         Release version string (default: 2.1.0)
#   --build <N>               CFBundleVersion build number (default: 3)
#   --arches <universal|all>  Package universal DMG only (default) or all 3 arch DMGs
#   --identity <NAME>         Code signing identity (env: DEVELOPER_ID_IDENTITY)
#   --notary-profile <NAME>   notarytool Keychain profile (default: jax-notary)
#   --out-dir <DIR>           Output directory (default: build/release/v<VER>)
#   --skip-build              Reuse existing built arm64 & x86_64 release binaries
#   --dry-run                 Verify unsigned release in a fresh subdirectory of
#                             --out-dir or build/release-dry-run (no notarization)
#   -h, --help                Show help
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="Jax Buffer"
EXEC_NAME="Jax Buffer"
BUNDLE_ID="top.jaxcn.buffer"
MIN_MACOS="14.0"
ENTITLEMENTS_FILE="${SCRIPT_DIR}/Release.entitlements"

VERSION="2.1.0"
BUILD_NUMBER="3"
ARCH_MODE="universal"
IDENTITY="${DEVELOPER_ID_IDENTITY:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-jax-notary}"
OUT_DIR=""
SKIP_BUILD=false
DRY_RUN=false

log()  { printf '\033[1;36m[JaxRelease]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[   OK    ]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[  WARN   ]\033[0m %s\n' "$*"; }
err()  { printf '\033[1;31m[  ERROR  ]\033[0m %s\n' "$*" >&2; }

usage() {
  sed -n '2,27p' "${BASH_SOURCE[0]}"
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)        VERSION="$2"; shift 2 ;;
    --build)          BUILD_NUMBER="$2"; shift 2 ;;
    --arches)         ARCH_MODE="$2"; shift 2 ;;
    --identity)       IDENTITY="$2"; shift 2 ;;
    --notary-profile) NOTARY_PROFILE="$2"; shift 2 ;;
    --out-dir)        OUT_DIR="$2"; shift 2 ;;
    --skip-build)     SKIP_BUILD=true; shift ;;
    --dry-run)        DRY_RUN=true; shift ;;
    -h|--help)        usage ;;
    *)                err "Unknown option: $1"; exit 1 ;;
  esac
done

case "${ARCH_MODE}" in
  universal) ARCH_TARGETS=(universal) ;;
  all)       ARCH_TARGETS=(universal arm64 x86_64) ;;
  *)         err "Invalid --arches '${ARCH_MODE}' (expected universal or all)"; exit 1 ;;
esac

if [[ ! -f "${ENTITLEMENTS_FILE}" ]]; then
  err "Missing entitlements file: ${ENTITLEMENTS_FILE}"
  exit 1
fi

if [[ ! "$VERSION" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ || ! "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
  err "Expected --version X.Y.Z and a numeric --build"
  exit 2
fi
if [[ "$DRY_RUN" == true ]]; then
  # Even an explicit --out-dir pointing at a published release must be safe.
  OUT_DIR="${OUT_DIR:-${APP_ROOT}/build/release-dry-run}"
else
  OUT_DIR="${OUT_DIR:-${APP_ROOT}/build/release/v${VERSION}}"
fi
[[ "$OUT_DIR" == /* ]] || OUT_DIR="$PWD/$OUT_DIR"

# 1. Verify signing identity & notarytool profile before compiling
if [[ "${DRY_RUN}" == false ]]; then
  if [[ -z "${IDENTITY}" ]]; then
    IDENTITY="$(security find-identity -v -p codesigning | grep -F "Developer ID Application:" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
  fi
  if [[ -z "${IDENTITY}" ]]; then
    err "No 'Developer ID Application' certificate found in Keychain."
    err "Install your Developer ID Application certificate or pass --identity \"Developer ID Application: ...\"."
    exit 1
  fi
  if [[ "${IDENTITY}" != "Developer ID Application: "* ]] || ! security find-identity -v -p codesigning | grep -F "\"${IDENTITY}\"" >/dev/null; then
    err "Signing identity not found or invalid in Keychain: ${IDENTITY}"
    exit 1
  fi
  log "Signing identity verified: ${IDENTITY}"

  if ! xcrun notarytool history --keychain-profile "${NOTARY_PROFILE}" >/dev/null 2>&1; then
    err "notarytool Keychain profile '${NOTARY_PROFILE}' is missing or unauthorized."
    err "Configure it with: xcrun notarytool store-credentials \"${NOTARY_PROFILE}\" --apple-id <EMAIL> --team-id <TEAM_ID> --password <APP_SPECIFIC_PASSWORD>"
    exit 1
  fi
  log "notarytool Keychain profile verified: ${NOTARY_PROFILE}"
else
  warn "DRY-RUN mode enabled: skipping Developer ID signing & Apple notarization."
fi

# 2. Preflight runtime asset validation
cd "${APP_ROOT}"
log "Running runtime asset integrity check..."
python3 scripts/check_runtime_assets.py
ok "Runtime asset manifest verified."

mkdir -p "${OUT_DIR}"
if [[ "$DRY_RUN" == true ]]; then
  OUT_DIR="$(mktemp -d "${OUT_DIR}/v${VERSION}-dry-run.XXXXXXXX")"
fi
WORK_DIR="$(mktemp -d "${OUT_DIR}/.jax-release.XXXXXXXX")"
if [[ "$DRY_RUN" == true ]]; then
  trap 'rm -rf "$WORK_DIR"' EXIT
fi

# 3. Compile arm64 and x86_64 SwiftPM Release executables
ARM64_TRIPLE="arm64-apple-macosx${MIN_MACOS}"
X64_TRIPLE="x86_64-apple-macosx${MIN_MACOS}"

# The packaged executable has no use for a developer's source path.
BUILD_OPTIONS=(--scratch-path "${SWIFTPM_SCRATCH_PATH:-$APP_ROOT/.build}" -c release
  -Xswiftc -DJAX_BUFFER_DISTRIBUTION -Xswiftc -file-prefix-map -Xswiftc "$APP_ROOT=."
  -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors)
if [[ "${SKIP_BUILD}" == false ]]; then
  log "Building Release executable for ${ARM64_TRIPLE}..."
  swift build "${BUILD_OPTIONS[@]}" --triple "${ARM64_TRIPLE}"
  log "Building Release executable for ${X64_TRIPLE}..."
  swift build "${BUILD_OPTIONS[@]}" --triple "${X64_TRIPLE}"
fi

ARM64_BIN="$(swift build "${BUILD_OPTIONS[@]}" --triple "${ARM64_TRIPLE}" --show-bin-path)/JaxBufferApp"
X64_BIN="$(swift build "${BUILD_OPTIONS[@]}" --triple "${X64_TRIPLE}" --show-bin-path)/JaxBufferApp"

if [[ ! -x "${ARM64_BIN}" || ! -x "${X64_BIN}" ]]; then
  err "Missing built Release binaries:"
  err "  arm64 : ${ARM64_BIN}"
  err "  x86_64: ${X64_BIN}"
  exit 1
fi

ARM64_ARCHS="$(lipo -archs "${ARM64_BIN}")"
X64_ARCHS="$(lipo -archs "${X64_BIN}")"
if [[ "${ARM64_ARCHS}" != "arm64" ]]; then
  err "Expected arm64 binary at ${ARM64_BIN}, got: ${ARM64_ARCHS}"
  exit 1
fi
if [[ "${X64_ARCHS}" != "x86_64" ]]; then
  err "Expected x86_64 binary at ${X64_BIN}, got: ${X64_ARCHS}"
  exit 1
fi

UNIVERSAL_BIN="${WORK_DIR}/JaxBufferApp.universal"
lipo -create "${ARM64_BIN}" "${X64_BIN}" -output "${UNIVERSAL_BIN}"
chmod +x "${UNIVERSAL_BIN}"
ok "Created universal Mach-O binary: $(lipo -archs "${UNIVERSAL_BIN}") ($(du -h "${UNIVERSAL_BIN}" | awk '{print $1}'))"

# Helper: assemble pure-native .app bundle for a target architecture
assemble_app_bundle() {
  local target="$1"
  local app_path="$2"
  local contents="${app_path}/Contents"
  local macos_dir="${contents}/MacOS"
  local res_dir="${contents}/Resources"

  rm -rf "${app_path}"
  mkdir -p "${macos_dir}" "${res_dir}"

  case "${target}" in
    universal) cp "${UNIVERSAL_BIN}" "${macos_dir}/${EXEC_NAME}" ;;
    arm64)     cp "${ARM64_BIN}" "${macos_dir}/${EXEC_NAME}" ;;
    x86_64)    cp "${X64_BIN}" "${macos_dir}/${EXEC_NAME}" ;;
  esac
  chmod +x "${macos_dir}/${EXEC_NAME}"

  "${SCRIPT_DIR}/stage_macos_assets.sh" "${res_dir}"

  cat > "${contents}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>${EXEC_NAME}</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key>
  <string>Jax</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUMBER}</string>
  <key>LSMinimumSystemVersion</key>
  <string>${MIN_MACOS}</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST
}

# Helper: verify Mach-O slices & bundle hygiene
verify_app_bundle() {
  local app_path="$1"
  local target="$2"
  local main_bin="${app_path}/Contents/MacOS/${EXEC_NAME}"
  local actual_archs
  actual_archs="$(lipo -archs "${main_bin}")"

  case "${target}" in
    universal)
      if [[ "${actual_archs}" != *"arm64"* || "${actual_archs}" != *"x86_64"* ]]; then
        err "Universal slice check failed: ${actual_archs}"
        exit 1
      fi
      ;;
    arm64|x86_64)
      if [[ "${actual_archs}" != "${target}" ]]; then
        err "Single-arch (${target}) slice check failed: ${actual_archs}"
        exit 1
      fi
      ;;
  esac

  if find "${app_path}" -name "*__preview.dylib" -o -name "*.debug.dylib" -o -name ".DS_Store" | grep -q .; then
    err "Unexpected debug/Finder artifact found inside Release bundle: ${app_path}"
    exit 1
  fi

  if ! LC_ALL=C grep -aFq -- "--validate-runtime-assets" "$main_bin"; then
    err "Executable predates the shared asset layout. Rebuild without --skip-build."
    exit 1
  fi
  if LC_ALL=C grep -aFq -e "/Users/" -e "$APP_ROOT/" "$main_bin"; then
    err "Personal local path found in executable!"
    exit 1
  fi
  if grep -rnI --include="*.plist" --include="*.json" "/Users/" "${app_path}/Contents" 2>/dev/null; then
    err "Personal local path found in bundle metadata!"
    exit 1
  fi

  if [[ ! -f "${app_path}/Contents/Resources/assets/runtime_assets_manifest.json" ||
        ! -f "${app_path}/Contents/Resources/AppIcon.icns" ||
        "$(ls -A "${app_path}/Contents/Resources" | wc -l)" -ne 2 ]]; then
    err "Unexpected resource layout: ${app_path}"
    exit 1
  fi

  local actual_bid
  actual_bid="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${app_path}/Contents/Info.plist")"
  local actual_ver
  actual_ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${app_path}/Contents/Info.plist")"
  if [[ "${actual_bid}" != "${BUNDLE_ID}" || "${actual_ver}" != "${VERSION}" ]]; then
    err "Unexpected Info.plist metadata: id=${actual_bid} ver=${actual_ver}"
    exit 1
  fi
  ok "Verified [${target}] Mach-O (${actual_archs}), Bundle ID (${actual_bid}), version (${actual_ver}), and hygiene."
}

# Helper: Hardened Runtime Developer ID signing
sign_app_bundle() {
  local app_path="$1"
  log "Signing .app bundle with Hardened Runtime: $(basename "${app_path}")"
  xattr -cr "${app_path}"

  # Sign any nested Mach-O binaries or dylibs if present
  if [[ -d "${app_path}/Contents/Frameworks" ]]; then
    find "${app_path}/Contents/Frameworks" -type f \( -name "*.dylib" -o -name "*.so" \) -print0 | while IFS= read -r -d '' dylib; do
      codesign --force --options runtime --timestamp --sign "${IDENTITY}" "${dylib}"
    done
    find "${app_path}/Contents/Frameworks" -maxdepth 2 -type d -name "*.framework" -print0 | while IFS= read -r -d '' fw; do
      codesign --force --options runtime --timestamp --sign "${IDENTITY}" "${fw}"
    done
  fi

  codesign --force --options runtime --timestamp \
    --entitlements "${ENTITLEMENTS_FILE}" \
    --sign "${IDENTITY}" \
    "${app_path}"

  codesign --verify --deep --strict --verbose=2 "${app_path}"
  local sig_info
  sig_info="$(codesign -dvv "${app_path}" 2>&1)"
  if ! grep -q "flags=0x10000(runtime)" <<< "${sig_info}"; then
    err "Hardened Runtime flag missing on ${app_path}!"
    exit 1
  fi
  if ! grep -q "Timestamp=" <<< "${sig_info}"; then
    err "Secure timestamp missing on ${app_path}!"
    exit 1
  fi
  ok "Hardened Runtime Developer ID signature verified: ${app_path}"
}

# Helper: create drag-to-Applications compressed .dmg with Finder layout
create_dmg_for_app() {
  local app_path="$1"
  local dmg_path="$2"
  local vol_name="$3"

  local stage_dir="${WORK_DIR}/dmg_stage_$(basename "${dmg_path}" .dmg)"
  local rw_dmg="${WORK_DIR}/rw_$(basename "${dmg_path}")"
  # All paths live under this invocation's fresh WORK_DIR.
  mkdir -p "${stage_dir}"

  ditto "${app_path}" "${stage_dir}/${APP_NAME}.app"
  ln -s /Applications "${stage_dir}/Applications"

  if [[ "$DRY_RUN" == true ]]; then
    # Build a real HFS+ image without mounting a volume or driving Finder in CI.
    cp "$stage_dir/$APP_NAME.app/Contents/Resources/AppIcon.icns" "$stage_dir/.VolumeIcon.icns"
    hdiutil makehybrid -hfs -hfs-volume-name "$vol_name" -o "$rw_dmg" "$stage_dir" >/dev/null
    hdiutil convert "$rw_dmg" -format UDZO -imagekey zlib-level=9 -o "$dmg_path" >/dev/null
    hdiutil verify "$dmg_path" >/dev/null
    rm -f "$rw_dmg"
    rm -rf "$stage_dir"
    ok "Verified dry-run DMG: $dmg_path"
    return
  fi

  local size_kb
  size_kb="$(du -sk "${stage_dir}" | awk '{print $1}')"
  local dmg_mb=$(( (size_kb / 1024) + 80 ))

  hdiutil create \
    -volname "${vol_name}" \
    -srcfolder "${stage_dir}" \
    -fs HFS+ \
    -format UDRW \
    -size "${dmg_mb}m" \
    "${rw_dmg}" >/dev/null

  local mount_out
  mount_out="$(hdiutil attach -readwrite -noverify -noautoopen "${rw_dmg}")"
  local dev_node
  dev_node="$(echo "${mount_out}" | awk '/^\/dev\// {print $1; exit}')"
  local mount_pt
  mount_pt="$(echo "${mount_out}" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"

  if [[ -n "${mount_pt}" && -d "${mount_pt}" ]]; then
    local app_icns="${stage_dir}/${APP_NAME}.app/Contents/Resources/AppIcon.icns"
    if [[ -f "${app_icns}" ]]; then
      cp "${app_icns}" "${mount_pt}/.VolumeIcon.icns"
      if command -v SetFile >/dev/null 2>&1; then
        SetFile -a C "${mount_pt}" || true
      fi
    fi

    osascript >/dev/null 2>&1 <<OSA || true
tell application "Finder"
  tell disk "${vol_name}"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {260, 180, 820, 520}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 108
    set text size of viewOptions to 13
    set position of item "${APP_NAME}.app" of container window to {155, 165}
    set position of item "Applications" of container window to {405, 165}
    close
    open
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA
    sync
    hdiutil detach "${dev_node}" -quiet || hdiutil detach "${dev_node}" -force -quiet
  fi

  hdiutil convert "${rw_dmg}" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -o "${dmg_path}" >/dev/null
  rm -f "${rw_dmg}"
  rm -rf "${stage_dir}"
  ok "Created DMG: ${dmg_path} ($(du -h "${dmg_path}" | awk '{print $1}'))"
}

# Helper: sign DMG and submit to Apple Notarization
sign_and_submit_dmg() {
  local dmg_path="$1"
  local dmg_base
  dmg_base="$(basename "${dmg_path}")"

  log "Signing DMG: ${dmg_base}"
  codesign --force --timestamp --sign "${IDENTITY}" "${dmg_path}"
  codesign --verify --verbose=2 "${dmg_path}"

  log "Uploading ${dmg_base} to Apple Notarization queue..."
  local submit_json="${WORK_DIR}/submit_${dmg_base}.json"
  xcrun notarytool submit "${dmg_path}" \
    --keychain-profile "${NOTARY_PROFILE}" \
    --no-wait \
    --output-format json > "${submit_json}"

  local sub_id
  sub_id="$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('id',''))" "${submit_json}")"
  if [[ -z "${sub_id}" ]]; then
    err "Failed to obtain submission id for ${dmg_base}"
    cat "${submit_json}" >&2 || true
    exit 1
  fi
  ok "Queued ${dmg_base} in Apple Notarization (id: ${sub_id})"
  echo "${sub_id}" > "${WORK_DIR}/id_${dmg_base}.txt"
}

# Helper: wait for Apple Notarization, staple ticket, and verify Gatekeeper
wait_staple_and_verify_dmg() {
  local dmg_path="$1"
  local sub_id="$2"
  local dmg_base
  dmg_base="$(basename "${dmg_path}")"

  log "Waiting for Apple Notarization on ${dmg_base} (id: ${sub_id})..."
  local wait_json="${WORK_DIR}/wait_${dmg_base}.json"
  if ! xcrun notarytool wait "${sub_id}" \
      --keychain-profile "${NOTARY_PROFILE}" \
      --output-format json > "${wait_json}"; then
    err "notarytool wait failed for ${dmg_base} (id: ${sub_id})!"
    cat "${wait_json}" >&2 || true
    xcrun notarytool log "${sub_id}" --keychain-profile "${NOTARY_PROFILE}" >&2 || true
    exit 1
  fi

  local status
  status="$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('status',''))" "${wait_json}")"
  if [[ "${status}" != "Accepted" ]]; then
    err "Apple notarization status for ${dmg_base}: ${status} (id: ${sub_id})"
    xcrun notarytool log "${sub_id}" --keychain-profile "${NOTARY_PROFILE}" >&2 || true
    exit 1
  fi
  ok "Notarization ACCEPTED for ${dmg_base} (id: ${sub_id})"

  log "Stapling notarization ticket to ${dmg_base}..."
  xcrun stapler staple "${dmg_path}"
  xcrun stapler validate "${dmg_path}"

  spctl -a -t open --context context:primary-signature -vv "${dmg_path}"

  local verify_mnt="${WORK_DIR}/verify_mnt_${dmg_base}"
  mkdir -p "${verify_mnt}"
  hdiutil attach -readonly -nobrowse -mountpoint "${verify_mnt}" "${dmg_path}" >/dev/null
  codesign --verify --deep --strict --verbose=2 "${verify_mnt}/${APP_NAME}.app"
  spctl -a -t exec -vv "${verify_mnt}/${APP_NAME}.app"
  hdiutil detach "${verify_mnt}" -quiet || hdiutil detach "${verify_mnt}" -force -quiet
  rmdir "${verify_mnt}" || true

  ok "Gatekeeper (spctl) + stapler + strict codesign PASSED for ${dmg_base}"
}

BUILT_DMGS=()
BUILT_NAMES=()

for target in "${ARCH_TARGETS[@]}"; do
  log "================ Processing [${target}] ================"
  STAGE_APP="${WORK_DIR}/${target}/${APP_NAME}.app"
  assemble_app_bundle "${target}" "${STAGE_APP}"
  verify_app_bundle "${STAGE_APP}" "${target}"

  if [[ "${DRY_RUN}" == false ]]; then
    sign_app_bundle "${STAGE_APP}"
  else
    codesign --force --deep --sign - "${STAGE_APP}"
    codesign --verify --deep --strict "${STAGE_APP}"
  fi

  if [[ "$target" == universal || "$target" == "$(uname -m)" ]]; then
    "${STAGE_APP}/Contents/MacOS/${EXEC_NAME}" --validate-runtime-assets
  fi

  DMG_NAME="JaxBuffer-v${VERSION}-macos-${target}.dmg"
  DMG_FILE="${WORK_DIR}/${DMG_NAME}"
  VOL_LABEL="${APP_NAME} ${VERSION}"
  create_dmg_for_app "${STAGE_APP}" "${DMG_FILE}" "${VOL_LABEL}"

  if [[ "${DRY_RUN}" == false ]]; then
    if [[ "${#ARCH_TARGETS[@]}" -eq 1 ]]; then
      dmg_base="$(basename "${DMG_FILE}")"
      log "Signing DMG: ${dmg_base}"
      codesign --force --timestamp --sign "${IDENTITY}" "${DMG_FILE}"
      codesign --verify --verbose=2 "${DMG_FILE}"
      log "Uploading ${dmg_base} to Apple Notarization and waiting in-session..."
      submit_json="${WORK_DIR}/submit_${dmg_base}.json"
      xcrun notarytool submit "${DMG_FILE}" \
        --keychain-profile "${NOTARY_PROFILE}" \
        --wait \
        --output-format json > "${submit_json}"
      status="$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('status',''))" "${submit_json}")"
      sub_id="$(python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('id',''))" "${submit_json}")"
      if [[ "${status}" != "Accepted" ]]; then
        err "Apple notarization status for ${dmg_base}: ${status} (id: ${sub_id})"
        xcrun notarytool log "${sub_id}" --keychain-profile "${NOTARY_PROFILE}" >&2 || true
        exit 1
      fi
      ok "Notarization ACCEPTED for ${dmg_base} (id: ${sub_id})"
      log "Stapling notarization ticket to ${dmg_base}..."
      xcrun stapler staple "${DMG_FILE}"
      xcrun stapler validate "${DMG_FILE}"
      spctl -a -t open --context context:primary-signature -vv "${DMG_FILE}"
      verify_mnt="${WORK_DIR}/verify_mnt_${dmg_base}"
      mkdir -p "${verify_mnt}"
      hdiutil attach -readonly -nobrowse -mountpoint "${verify_mnt}" "${DMG_FILE}" >/dev/null
      codesign --verify --deep --strict --verbose=2 "${verify_mnt}/${APP_NAME}.app"
      spctl -a -t exec -vv "${verify_mnt}/${APP_NAME}.app"
      hdiutil detach "${verify_mnt}" -quiet || hdiutil detach "${verify_mnt}" -force -quiet
      rmdir "${verify_mnt}" || true
      ok "Gatekeeper (spctl) + stapler + strict codesign PASSED for ${dmg_base}"
    else
      sign_and_submit_dmg "${DMG_FILE}"
    fi
  fi

  BUILT_DMGS+=("${DMG_FILE}")
  BUILT_NAMES+=("${DMG_NAME}")
done

if [[ "${DRY_RUN}" == false && "${#ARCH_TARGETS[@]}" -gt 1 ]]; then
  for dmg_file in "${BUILT_DMGS[@]}"; do
    sub_id="$(cat "${WORK_DIR}/id_$(basename "${dmg_file}").txt")"
    wait_staple_and_verify_dmg "${dmg_file}" "${sub_id}"
  done
fi

log "Generating SHA256SUMS.txt..."
(
  cd "${WORK_DIR}"
  shasum -a 256 "${BUILT_NAMES[@]}" > SHA256SUMS.txt
)
# Leave existing artifacts intact through signing, notarization and verification.
mv -f "${BUILT_DMGS[@]}" "${WORK_DIR}/SHA256SUMS.txt" "${OUT_DIR}/"
rm -rf "${WORK_DIR}"

echo ""
ok "All release artifacts ready in: ${OUT_DIR}"
ls -lh "${OUT_DIR}"
echo ""
cat "${OUT_DIR}/SHA256SUMS.txt"
