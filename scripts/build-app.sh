#!/usr/bin/env bash
# Builds "build/Sound Equalizer.app" from the Swift package.
#   ./scripts/build-app.sh            # release build, ad-hoc signed
#   SIGN_ID="Apple Development: Name (TEAMID)" ./scripts/build-app.sh
#   VERSION=1.2.0 ./scripts/build-app.sh   # stamps the version (used by the release workflow)
# A stable signing identity keeps the macOS audio permission between rebuilds.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="SoundEqualizer"          # executable / zip name (no spaces)
APP_DISPLAY_NAME="Sound Equalizer"  # .app bundle name
CONFIG="${CONFIG:-release}"
SIGN_ID="${SIGN_ID:--}"
APP_DIR="build/${APP_DISPLAY_NAME}.app"

LOG="build/build.log"

DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
if [[ "${DEV_DIR}" == *CommandLineTools* ]]; then
  echo "!! Warning: using Command Line Tools (${DEV_DIR})."
  echo "   Some SwiftUI macros are missing there. If the build fails, switch to full Xcode:"
  echo "   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
  echo ""
fi
mkdir -p build

echo "==> swift build (${CONFIG}) — full log: ${LOG}"
if ! swift build -c "${CONFIG}" --arch arm64 2>&1 | tee "${LOG}"; then
  echo ""
  echo "!! Build failed. Errors:"
  grep -E "error:" "${LOG}" | sort -u | head -40 || true
  echo ""
  echo "!! Full log saved to ${LOG}"
  exit 1
fi
BIN_DIR="$(swift build -c "${CONFIG}" --arch arm64 --show-bin-path)"

echo "==> Assembling ${APP_DIR}"
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources"
cp "${BIN_DIR}/${APP_NAME}" "${APP_DIR}/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "${APP_DIR}/Contents/Info.plist"
cp Resources/AppIcon.icns "${APP_DIR}/Contents/Resources/AppIcon.icns"

if [[ -n "${VERSION:-}" ]]; then
  VERSION="${VERSION#v}"
  echo "==> Stamping version ${VERSION}"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${APP_DIR}/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${VERSION}" "${APP_DIR}/Contents/Info.plist"
fi

echo "==> Code signing (identity: ${SIGN_ID})"
codesign --force --timestamp=none --sign "${SIGN_ID}" "${APP_DIR}"
codesign --verify --verbose=1 "${APP_DIR}"

if [[ "${ZIP:-0}" == "1" ]]; then
  echo "==> Creating build/${APP_NAME}.zip"
  rm -f "build/${APP_NAME}.zip"
  ditto -c -k --keepParent "${APP_DIR}" "build/${APP_NAME}.zip"
fi

echo "==> Done: ${APP_DIR}"
echo "    Run:     open \"${APP_DIR}\""
echo "    Install: cp -R \"${APP_DIR}\" /Applications/"
