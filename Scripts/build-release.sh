#!/usr/bin/env bash
#
# Release build → sign → notarize → DMG. Designed to run unattended from
# CI (.github/workflows/release.yml), same model as tvara's pipeline.
# All credentials come from env vars; nothing is interactive.
#
# Required env vars:
#   SIGNING_IDENTITY     SHA-1 of the "Developer ID Application" cert in
#                        the active keychain. CI computes this with
#                        `security find-identity` after importing the
#                        .p12. Locally:
#                          security find-identity -v -p codesigning \
#                            | grep "Developer ID Application"
#   APPLE_ID             Apple ID of the developer account.
#   APPLE_TEAM_ID        10-char Team ID matching the cert (A5CY2872LP).
#   APPLE_APP_PASSWORD   App-specific password from account.apple.com
#                        (NOT the Apple ID login password).
#
# Produces:
#   dist/Velvet.app     — signed + notarized + stapled bundle
#   Velvet-<ver>.dmg    — signed + notarized DMG ready for distribution
#
set -euo pipefail

APP_NAME="Velvet"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="${ROOT}/dist/${APP_NAME}.app"
CONTENTS="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS}/MacOS"
RESOURCES_DIR="${CONTENTS}/Resources"

# ---- 0. Validate env ----
: "${SIGNING_IDENTITY:?SIGNING_IDENTITY must be set (cert SHA-1 hash)}"
: "${APPLE_ID:?APPLE_ID must be set}"
: "${APPLE_TEAM_ID:?APPLE_TEAM_ID must be set}"
: "${APPLE_APP_PASSWORD:?APPLE_APP_PASSWORD must be set}"

VERSION="$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "${ROOT}/Info.plist")"
DMG_NAME="${APP_NAME}-${VERSION}.dmg"
DMG_PATH="${ROOT}/${DMG_NAME}"

echo "==> Building ${APP_NAME} ${VERSION}"

# ---- 1. Build release binary, arm64-only ----
cd "${ROOT}"
swift build -c release --arch arm64

BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
BINARY="${BIN_DIR}/${APP_NAME}"
[[ -f "${BINARY}" ]] || { echo "build failed: ${BINARY} missing"; exit 1; }

# ---- 2. Assemble .app bundle ----
echo "==> Assembling ${APP_DIR}"
rm -rf "${APP_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BINARY}" "${MACOS_DIR}/${APP_NAME}"
cp "${ROOT}/Info.plist" "${CONTENTS}/Info.plist"
cp "${ROOT}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"

# ---- 3. Code-sign with hardened runtime ----
echo "==> codesign ${APP_DIR}"
codesign --force --deep --options runtime --timestamp \
    --sign "${SIGNING_IDENTITY}" \
    "${APP_DIR}"

codesign --verify --deep --strict --verbose=2 "${APP_DIR}"

# ---- 4. Notarize the .app ----
ZIP_FOR_NOTARY="${ROOT}/${APP_NAME}-notary.zip"
echo "==> Zipping for notarization"
rm -f "${ZIP_FOR_NOTARY}"
/usr/bin/ditto -c -k --keepParent "${APP_DIR}" "${ZIP_FOR_NOTARY}"

echo "==> Submitting .app to notary service (2-10 min)"
xcrun notarytool submit "${ZIP_FOR_NOTARY}" \
    --apple-id "${APPLE_ID}" \
    --team-id "${APPLE_TEAM_ID}" \
    --password "${APPLE_APP_PASSWORD}" \
    --wait

echo "==> Stapling ticket"
xcrun stapler staple "${APP_DIR}"
xcrun stapler validate "${APP_DIR}"
rm -f "${ZIP_FOR_NOTARY}"

# ---- 5. Build DMG ----
echo "==> Building ${DMG_NAME}"
rm -f "${DMG_PATH}"
create-dmg \
    --volname "${APP_NAME}" \
    --window-pos 200 120 \
    --window-size 600 400 \
    --icon-size 100 \
    --icon "${APP_NAME}.app" 175 190 \
    --hide-extension "${APP_NAME}.app" \
    --app-drop-link 425 190 \
    "${DMG_PATH}" \
    "${APP_DIR}"

# ---- 6. Sign + notarize the DMG itself ----
# Gatekeeper runs a separate check on the DMG when the user mounts it,
# independent of the .app inside.
echo "==> codesign DMG"
codesign --force --sign "${SIGNING_IDENTITY}" --timestamp "${DMG_PATH}"

echo "==> Notarizing DMG"
xcrun notarytool submit "${DMG_PATH}" \
    --apple-id "${APPLE_ID}" \
    --team-id "${APPLE_TEAM_ID}" \
    --password "${APPLE_APP_PASSWORD}" \
    --wait
xcrun stapler staple "${DMG_PATH}"

echo ""
echo "==> Done. Release artifact:"
echo "    ${DMG_PATH}"
