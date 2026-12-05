#!/bin/bash
# Creates a self-signed code-signing identity for local builds, in a keychain that belongs to
# this checkout (.signing/, git-ignored). Your login keychain is not touched.
#
# Why: macOS ties privacy grants (Full Disk Access, used to read QQ Music's library) to the
# app's signature. An ad-hoc signature changes with every build, so the grant is lost each
# time; with this identity the signature stays the same and the grant sticks.
# Run once; Scripts/build.sh picks the identity up automatically.
set -euo pipefail
cd "$(dirname "$0")/.."

NAME="SideLyrics Local Signing"
DIR="$PWD/.signing"
KEYCHAIN="$DIR/signing.keychain-db"

if [ -f "$KEYCHAIN" ]; then
  echo "Signing identity already set up in $KEYCHAIN"
  exit 0
fi

mkdir -p "$DIR"
chmod 700 "$DIR"
PASSWORD="$(/usr/bin/openssl rand -hex 16)"
(umask 077; printf '%s' "$PASSWORD" > "$DIR/password")

cat > "$DIR/cert.conf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$DIR/cert.conf" \
  -keyout "$DIR/key.pem" -out "$DIR/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -name "$NAME" \
  -out "$DIR/identity.p12" -passout "pass:$PASSWORD"

security create-keychain -p "$PASSWORD" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"
security unlock-keychain -p "$PASSWORD" "$KEYCHAIN"
security import "$DIR/identity.p12" -k "$KEYCHAIN" -P "$PASSWORD" -T /usr/bin/codesign >/dev/null
# Lets codesign use the key without a confirmation dialog.
security set-key-partition-list -S apple-tool:,apple: -s -k "$PASSWORD" "$KEYCHAIN" >/dev/null
rm -f "$DIR/key.pem" "$DIR/identity.p12" "$DIR/cert.conf"
echo "Created signing identity \"$NAME\" in $KEYCHAIN"
