#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACAPP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${MACAPP_DIR}"

APP_NAME="PromptRoom"
SCHEME="PromptRoom"
CONFIGURATION="Release"
IDENTITY="${IDENTITY:?Set IDENTITY to your Developer ID Application signing identity}"
KEYCHAIN_PROFILE="${KEYCHAIN_PROFILE:?Set KEYCHAIN_PROFILE to your notarytool keychain profile name}"
ENTITLEMENTS="Resources/PromptRoom.entitlements"
DERIVED_DATA=".xcode-build"
BUILD_DIR="${DERIVED_DATA}/Build/Products/${CONFIGURATION}"
APP_PATH="${BUILD_DIR}/${APP_NAME}.app"
LOCAL_APP_PATH="./${APP_NAME}.app"
DMG_PATH="./${APP_NAME}.dmg"
STAGING_DIR="./dist/dmg_staging"

if [ ! -f "Resources/CoreImageAdapter/adapters.safetensors" ]; then
  echo "ERROR: Missing Resources/CoreImageAdapter/adapters.safetensors."
  echo "Run ./scripts/fetch_adapter.sh first."
  exit 1
fi

echo "=== 1. Regenerating ${APP_NAME}.xcodeproj via xcodegen ==="
xcodegen generate

echo "=== 2. Building ${APP_NAME} (${CONFIGURATION}, arm64) ==="
xcodebuild -project "${APP_NAME}.xcodeproj" \
  -scheme "${SCHEME}" \
  -configuration "${CONFIGURATION}" \
  -destination 'platform=macOS,arch=arm64' \
  -clonedSourcePackagesDirPath .spm-cache \
  -derivedDataPath "${DERIVED_DATA}" \
  CODE_SIGNING_ALLOWED=NO \
  build

echo "=== 3. Inside-out Developer ID + Hardened Runtime signing ==="
if [ -d "${APP_PATH}/Contents/Frameworks" ]; then
  find "${APP_PATH}/Contents/Frameworks" -type f \( -name "*.dylib" -o -name "*.so" \) -print0 | while IFS= read -r -d '' bin; do
    echo "  Signing nested binary: ${bin}"
    codesign --force --options runtime --timestamp --sign "${IDENTITY}" "${bin}"
  done
fi

codesign --force --options runtime --timestamp \
  --entitlements "${ENTITLEMENTS}" \
  --sign "${IDENTITY}" \
  "${APP_PATH}"

echo "=== 4. Verifying ${APP_NAME}.app signature ==="
codesign --verify --deep --strict --verbose=2 "${APP_PATH}"
codesign -dv --verbose=4 "${APP_PATH}" 2>&1 | grep -E "Authority=|TeamIdentifier=|Identifier=|flags="

echo "=== 5. Updating local ${LOCAL_APP_PATH} ==="
rm -rf "${LOCAL_APP_PATH}"
cp -R "${APP_PATH}" "${LOCAL_APP_PATH}"

echo "=== 6. Staging files for ${DMG_PATH} ==="
rm -rf ./dist
mkdir -p "${STAGING_DIR}"
cp -R "${LOCAL_APP_PATH}" "${STAGING_DIR}/"
ln -s /Applications "${STAGING_DIR}/Applications"

echo "=== 7. Creating ${DMG_PATH} ==="
rm -f "${DMG_PATH}"
hdiutil create -volname "${APP_NAME}" \
  -srcfolder "${STAGING_DIR}" \
  -ov -format UDZO \
  "${DMG_PATH}"

echo "=== 8. Code signing ${DMG_PATH} ==="
codesign --force --timestamp \
  --sign "${IDENTITY}" \
  "${DMG_PATH}"

echo "=== 9. Submitting ${DMG_PATH} to Apple Notary Service ==="
xcrun notarytool submit "${DMG_PATH}" \
  --keychain-profile "${KEYCHAIN_PROFILE}" \
  --wait

echo "=== 10. Stapling notarization tickets to BOTH ${DMG_PATH} and ${LOCAL_APP_PATH} ==="
xcrun stapler staple "${DMG_PATH}"
xcrun stapler staple "${LOCAL_APP_PATH}"
touch "${LOCAL_APP_PATH}"

echo "=== 11. Verifying Gatekeeper acceptance ==="
spctl -a -vv -t exec "${LOCAL_APP_PATH}"
spctl -a -vv -t install "${DMG_PATH}"

echo "=== SUCCESS! ${LOCAL_APP_PATH} and ${DMG_PATH} are signed, notarized, and stapled. ==="
