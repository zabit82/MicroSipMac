#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="MicroSIPMac"
SCHEME="MicroSIPMac"
CONFIGURATION="${CONFIGURATION:-Release}"
ARCH="${ARCH:-arm64}"
DERIVED_DATA="${DERIVED_DATA:-${ROOT_DIR}/.build/DerivedData}"
OUTPUT_DIR="${OUTPUT_DIR:-${ROOT_DIR}/dist}"
DMG_PATH="${OUTPUT_DIR}/${APP_NAME}.dmg"
SHA_PATH="${DMG_PATH}.sha256"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "ERROR: xcodegen not found. Install it with: brew install xcodegen" >&2
  exit 1
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "ERROR: xcodebuild not found. Install Xcode and Command Line Tools." >&2
  exit 1
fi

if [ ! -f "${ROOT_DIR}/vendor/pjsip/pjsip.xcconfig" ]; then
  echo "vendor/pjsip/pjsip.xcconfig not found; building PJSIP..."
  "${ROOT_DIR}/scripts/build-pjsip.sh"
fi

echo "Generating Xcode project..."
(cd "${ROOT_DIR}" && xcodegen generate)

echo "Building ${SCHEME} (${CONFIGURATION}, ${ARCH})..."
xcodebuild \
  -project "${ROOT_DIR}/${APP_NAME}.xcodeproj" \
  -scheme "${SCHEME}" \
  -configuration "${CONFIGURATION}" \
  -destination "platform=macOS,arch=${ARCH}" \
  -derivedDataPath "${DERIVED_DATA}" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="-" \
  ENABLE_HARDENED_RUNTIME=NO \
  build

APP_PATH="${DERIVED_DATA}/Build/Products/${CONFIGURATION}/${APP_NAME}.app"
if [ ! -d "${APP_PATH}" ]; then
  echo "ERROR: Built app not found at ${APP_PATH}" >&2
  exit 1
fi

echo "Verifying app signature..."
codesign --verify --deep --strict "${APP_PATH}"

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/${APP_NAME}-dmg.XXXXXX")"
cleanup() {
  rm -rf "${STAGING_DIR}"
}
trap cleanup EXIT

echo "Preparing DMG staging directory..."
ditto "${APP_PATH}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

mkdir -p "${OUTPUT_DIR}"
rm -f "${DMG_PATH}" "${SHA_PATH}"

echo "Creating ${DMG_PATH}..."
hdiutil create \
  -volname "${APP_NAME}" \
  -srcfolder "${STAGING_DIR}" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "${DMG_PATH}"

echo "Verifying ${DMG_PATH}..."
hdiutil verify "${DMG_PATH}"

SHA256="$(shasum -a 256 "${DMG_PATH}" | awk '{print $1}')"
echo "${SHA256}  $(basename "${DMG_PATH}")" > "${SHA_PATH}"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_PATH}/Contents/Info.plist" 2>/dev/null || echo 'unknown')"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${APP_PATH}/Contents/Info.plist" 2>/dev/null || echo 'unknown')"
SIZE="$(du -sh "${DMG_PATH}" | awk '{print $1}')"

echo ""
echo "Done!"
echo "  App:     ${APP_NAME} ${VERSION} (${BUILD})"
echo "  DMG:     ${DMG_PATH} (${SIZE})"
echo "  SHA-256: ${SHA256}"
echo "  Check:   ${SHA_PATH}"
