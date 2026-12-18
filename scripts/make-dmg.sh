#!/bin/bash
# Builds BootBaker in Release and packages it as dist/BootBaker-<version>.dmg
# (the app plus an Applications shortcut to drag it onto).
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(awk -F'"' '/MARKETING_VERSION/ {print $2; exit}' project.yml)
xcodebuild -project BootBaker.xcodeproj -scheme BootBaker -configuration Release \
  -derivedDataPath build/Release -allowProvisioningUpdates build -quiet
APP=build/Release/Build/Products/Release/BootBaker.app
codesign --verify --deep --strict "$APP"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/BootBaker.app"
ln -s /Applications "$STAGE/Applications"

mkdir -p dist
DMG="dist/BootBaker-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "BootBaker $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG" >/dev/null
# Pick a usable identity by fingerprint (names can repeat, e.g. alongside a revoked certificate).
IDENT=$( (security find-identity -v -p codesigning | grep -v REVOKED | grep -E "Developer ID Application" || true) | awk '{print $2; exit}')
[ -n "$IDENT" ] || IDENT=$(security find-identity -v -p codesigning | grep -v REVOKED | grep -E "Apple Development" | awk '{print $2; exit}')
codesign --force --sign "$IDENT" --timestamp=none "$DMG"
echo "$DMG"
