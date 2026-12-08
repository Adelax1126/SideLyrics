#!/bin/bash
# Builds the app and packages it for a GitHub release:
#   build/SideLyrics-<version>.dmg   the app beside a link to /Applications, to drag across
#   build/SideLyrics-<version>.zip
#
# Sign releases with the same identity every time (.signing/ or CODESIGN_IDENTITY):
# Full Disk Access grants are tied to it, so users keep theirs across updates.
set -euo pipefail
cd "$(dirname "$0")/.."

./Scripts/build.sh

APP=build/SideLyrics.app
if codesign -dv "$APP" 2>&1 | grep -q 'Signature=adhoc'; then
  echo "Refusing to package an ad-hoc signed build: run Scripts/setup-signing.sh or set CODESIGN_IDENTITY." >&2
  exit 1
fi
source Scripts/signing.sh

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
ZIP="build/SideLyrics-$VERSION.zip"
DMG="build/SideLyrics-$VERSION.dmg"

rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/SideLyrics.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "SideLyrics $VERSION" -srcfolder "$STAGE" -fs HFS+ -format ULFO "$DMG"
codesign --force --identifier com.adelax.sidelyrics.dmg "${SIGN[@]}" "$DMG"

shasum -a 256 "$DMG" "$ZIP"
echo "Packaged $DMG and $ZIP"
