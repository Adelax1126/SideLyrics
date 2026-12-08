#!/bin/bash
# Builds the app and zips it for a GitHub release: build/SideLyrics-<version>.zip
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

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
ZIP="build/SideLyrics-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
shasum -a 256 "$ZIP"
echo "Packaged $ZIP"
