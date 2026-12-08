#!/bin/bash
# Builds build/SideLyrics.app (release) from the SwiftPM target and the perl-hosted helper dylib.
#
# Signing: see Scripts/signing.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/SideLyrics.app
swift build -c release
BIN="$(swift build -c release --show-bin-path)/SideLyrics"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SideLyrics"
cp Scripts/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# /usr/bin/perl is arm64e on Apple Silicon, so the helper needs that slice too.
clang -dynamiclib -fobjc-arc -O2 -arch arm64 -arch arm64e -arch x86_64 -mmacosx-version-min=12.0 \
  -framework Foundation Helper/npbridge.m -o "$APP/Contents/Resources/libnpbridge.dylib"

source Scripts/signing.sh
codesign --force "${SIGN[@]}" "$APP/Contents/Resources/libnpbridge.dylib"
codesign --force "${SIGN[@]}" "$APP"
echo "Built $APP (signed with: ${SIGN[*]: -1})"
