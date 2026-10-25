#!/bin/zsh
# Creates a local, self-signed code-signing identity for ScreenSage.
#
# Why: macOS ties Input Monitoring, Microphone, Speech Recognition, and Screen
# Recording grants to the app's signature. An ad-hoc signature is identified by
# its cdhash, which changes on every rebuild, so the grant is silently invalidated
# each time. Signing with a stable certificate keeps the TCC requirement identical.
#
# This is a local development identity only. It is not trusted by Gatekeeper
# and is not a substitute for an Apple Developer certificate before distribution.

set -euo pipefail

IDENTITY="ScreenSage Local Signing"
KEYCHAIN="$HOME/Library/Keychains/screensage-signing.keychain-db"
KEYCHAIN_PASSWORD="screensage-local"

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "$IDENTITY"; then
    echo "Signing identity '$IDENTITY' already exists."
    exit 0
fi

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/openssl.cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = v3
prompt = no

[dn]
CN = ScreenSage Local Signing

[v3]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$TMP_DIR/key.pem" \
    -out "$TMP_DIR/cert.pem" \
    -config "$TMP_DIR/openssl.cnf" >/dev/null 2>&1

# macOS `security import` cannot read OpenSSL 3's default PKCS12 encryption,
# so export with the legacy RC2/3DES scheme (SHA1 MAC) it understands.
openssl pkcs12 -export -legacy \
    -inkey "$TMP_DIR/key.pem" \
    -in "$TMP_DIR/cert.pem" \
    -out "$TMP_DIR/identity.p12" \
    -name "$IDENTITY" \
    -passout "pass:$KEYCHAIN_PASSWORD" >/dev/null 2>&1

if [ ! -f "$KEYCHAIN" ]; then
    security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
fi

security set-keychain-settings -lut 86400 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"

# -A avoids a keychain prompt for every codesign invocation. The key belongs to a
# throwaway local identity, not to anything that can sign a distributed build.
security import "$TMP_DIR/identity.p12" \
    -k "$KEYCHAIN" \
    -P "$KEYCHAIN_PASSWORD" \
    -A >/dev/null

security set-key-partition-list \
    -S apple-tool:,apple:,codesign: \
    -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null 2>&1 || true

# Keep the existing user keychain search list and append ours.
EXISTING=()
while IFS= read -r line; do
    [ -n "$line" ] && EXISTING+=("$line")
done < <(security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"$//')

if ! printf '%s\n' "${EXISTING[@]}" | grep -qx "$KEYCHAIN"; then
    security list-keychains -d user -s "${EXISTING[@]}" "$KEYCHAIN"
fi

echo "Created signing identity '$IDENTITY' in $KEYCHAIN"
security find-identity -p codesigning "$KEYCHAIN" | tail -3
