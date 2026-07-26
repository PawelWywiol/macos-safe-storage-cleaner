#!/bin/bash
# Signs, notarizes and staples the app for distribution to other Macs.
#
# Not needed to run locally — Scripts/bundle.sh ad-hoc signs, which is enough for this machine.
# This script takes over once a Developer ID is available.
#
# No Xcode required: notarytool ships with Command Line Tools (verified: 1.1.2 at
# /Library/Developer/CommandLineTools/usr/bin/notarytool).
#
# One-time setup, stores the credentials in the keychain:
#   xcrun notarytool store-credentials "SafeStorageCleaner" \
#       --apple-id "you@example.com" --team-id TEAMID --password "app-specific-password"
#
# Usage:
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" ./Scripts/sign-notarize.sh
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="SafeStorageCleaner"
BUNDLE="dist/${APP_NAME}.app"
ARCHIVE="dist/${APP_NAME}.zip"
KEYCHAIN_PROFILE="${KEYCHAIN_PROFILE:-SafeStorageCleaner}"

if [ -z "${DEVELOPER_ID:-}" ]; then
    echo "error: set DEVELOPER_ID, e.g." >&2
    echo "  DEVELOPER_ID=\"Developer ID Application: Name (TEAMID)\" $0" >&2
    echo "  security find-identity -v -p codesigning   # lists what you have" >&2
    exit 1
fi

./Scripts/bundle.sh release

echo "==> Signing with Developer ID"
# --options runtime enables the hardened runtime. Notarization is rejected without it.
# Any embedded helper binary would have to be signed first, inside out; there are none today.
codesign --force --options runtime --timestamp \
    --entitlements Resources/SafeStorageCleaner.entitlements \
    --sign "$DEVELOPER_ID" \
    "$BUNDLE"

codesign --verify --deep --strict --verbose=2 "$BUNDLE"

echo "==> Submitting for notarization"
rm -f "$ARCHIVE"
ditto -c -k --keepParent "$BUNDLE" "$ARCHIVE"
xcrun notarytool submit "$ARCHIVE" --keychain-profile "$KEYCHAIN_PROFILE" --wait

echo "==> Stapling"
xcrun stapler staple "$BUNDLE"

echo "==> Verifying as Gatekeeper would"
spctl --assess --verbose=4 --type exec "$BUNDLE"

echo "==> Done: ${BUNDLE}"
