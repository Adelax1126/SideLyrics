#!/bin/bash
# Builds build/SideLyrics.app (release) from the SwiftPM target and the perl-hosted helper dylib.
#
# Signing, in order of preference:
#   CODESIGN_IDENTITY=<name>   an identity from your keychains (e.g. a Developer ID)
#   .signing/                  the local identity made by Scripts/setup-signing.sh
#   ad-hoc                     works, but privacy grants are lost on every rebuild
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

LOCAL_KEYCHAIN="$PWD/.signing/signing.keychain-db"
if [ -n "${CODESIGN_IDENTITY:-}" ]; then
  SIGN=(--sign "$CODESIGN_IDENTITY")
elif [ -f "$LOCAL_KEYCHAIN" ]; then
  security unlock-keychain -p "$(cat .signing/password)" "$LOCAL_KEYCHAIN"
  SIGN=(--keychain "$LOCAL_KEYCHAIN" --sign "SideLyrics Local Signing")
else
  SIGN=(--sign -)
fi
codesign --force "${SIGN[@]}" "$APP/Contents/Resources/libnpbridge.dylib"
codesign --force "${SIGN[@]}" "$APP"
echo "Built $APP (signed with: ${SIGN[*]: -1})"
