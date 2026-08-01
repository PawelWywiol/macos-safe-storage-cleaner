#!/bin/bash
# Builds SafeStorageCleaner.app from the SPM executable.
#
# No Xcode required: SwiftPM emits a bare Mach-O, and everything else a .app needs is
# assembled here. Icons go through iconutil rather than an asset catalog, because actool
# ships only with the full Xcode.
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIGURATION="${1:-release}"
APP_NAME="SafeStorageCleaner"
EXECUTABLE="SafeStorageApp"
BUNDLE="dist/${APP_NAME}.app"

echo "==> Building (${CONFIGURATION})"
swift build -c "$CONFIGURATION" --arch arm64

BUILD_DIR=".build/arm64-apple-macosx/${CONFIGURATION}"

echo "==> Assembling ${BUNDLE}"
rm -rf "$BUNDLE"
mkdir -p "${BUNDLE}/Contents/MacOS" "${BUNDLE}/Contents/Resources"

cp "${BUILD_DIR}/${EXECUTABLE}" "${BUNDLE}/Contents/MacOS/${EXECUTABLE}"
cp Resources/Info.plist "${BUNDLE}/Contents/Info.plist"

# SPM puts target resources in a sibling bundle; the executable resolves Bundle.module
# relative to its own location, so the bundle must travel with it.
if [ -d "${BUILD_DIR}/SafeStorageCleaner_SafeStorageCore.bundle" ]; then
    cp -R "${BUILD_DIR}/SafeStorageCleaner_SafeStorageCore.bundle" "${BUNDLE}/Contents/Resources/"
fi

# Info.plist declares CFBundleIconFile unconditionally, so a missing icon would ship an app
# whose icon silently falls back to the generic one. Regenerate rather than tolerate that.
if [ ! -f "Resources/AppIcon.icns" ]; then
    echo "==> Generating icon"
    swift Scripts/make-icon.swift
fi
cp Resources/AppIcon.icns "${BUNDLE}/Contents/Resources/"

echo "==> Signing (ad-hoc)"
# Ad-hoc signing is enough to run locally and to be granted Full Disk Access.
# Scripts/sign-notarize.sh takes over once a Developer ID is available.
codesign --force --sign - \
    --entitlements Resources/SafeStorageCleaner.entitlements \
    "$BUNDLE"

codesign --verify --strict --verbose=1 "$BUNDLE"

echo "==> Done: ${BUNDLE}"
echo "    Run:      open ${BUNDLE}"
# Start-at-login records the bundle's path, and this one is deleted by the next build.
echo "    Install:  cp -R ${BUNDLE} /Applications/   (required for start-at-login)"
echo "    Full Disk Access must be granted manually the first time:"
echo "    System Settings → Privacy & Security → Full Disk Access"
