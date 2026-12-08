# Sourced by build.sh and package.sh: sets SIGN to the codesign arguments, in order of preference
#   CODESIGN_IDENTITY=<name>   an identity from your keychains (e.g. a Developer ID)
#   .signing/                  the local identity made by Scripts/setup-signing.sh
#   ad-hoc                     works, but privacy grants are lost on every rebuild
LOCAL_KEYCHAIN="$PWD/.signing/signing.keychain-db"
if [ -n "${CODESIGN_IDENTITY:-}" ]; then
  SIGN=(--sign "$CODESIGN_IDENTITY")
elif [ -f "$LOCAL_KEYCHAIN" ]; then
  security unlock-keychain -p "$(cat .signing/password)" "$LOCAL_KEYCHAIN"
  SIGN=(--keychain "$LOCAL_KEYCHAIN" --sign "SideLyrics Local Signing")
else
  SIGN=(--sign -)
fi
