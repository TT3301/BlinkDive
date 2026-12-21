#!/bin/sh
# Create a persistent local self-signed code-signing certificate named
# "BlinkDive Dev" in the user's Login Keychain so macOS preserves
# Accessibility, Screen Recording, and Microphone TCC grants across rebuilds.
set -eu

CERT_NAME="${BLINKDIVE_CERT_NAME:-BlinkDive Dev}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -Fq "\"$CERT_NAME\""; then
  echo "==> Code-signing certificate \"$CERT_NAME\" already exists in Login Keychain."
  security find-identity -v -p codesigning "$KEYCHAIN" | grep -F "\"$CERT_NAME\""
  exit 0
fi

command -v openssl >/dev/null 2>&1 || {
  echo "error: openssl is required to generate \"$CERT_NAME\"." >&2
  exit 1
}

TMPDIR_CERT="$(mktemp -d "${TMPDIR:-/tmp}/blinkdive-cert.XXXXXX")"
trap 'rm -rf "$TMPDIR_CERT"' EXIT INT TERM

CFG="$TMPDIR_CERT/cert.cnf"
KEY="$TMPDIR_CERT/dev.key"
CRT="$TMPDIR_CERT/dev.crt"
P12="$TMPDIR_CERT/dev.p12"
PASS="$(openssl rand -hex 16)"

cat > "$CFG" <<EOF
[req]
distinguished_name = dn
prompt = no
x509_extensions = codesign_ext

[dn]
CN = $CERT_NAME

[codesign_ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

echo "==> Generating self-signed code-signing certificate \"$CERT_NAME\" (valid 10 years)"
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$KEY" -out "$CRT" \
  -days 3650 -config "$CFG" 2>/dev/null

if ! openssl pkcs12 -export -legacy -out "$P12" -inkey "$KEY" -in "$CRT" -passout "pass:$PASS" 2>/dev/null; then
  openssl pkcs12 -export -out "$P12" -inkey "$KEY" -in "$CRT" -passout "pass:$PASS" 2>/dev/null
fi

echo "==> Importing \"$CERT_NAME\" into $KEYCHAIN"
security import "$P12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign -T /usr/bin/security >/dev/null

echo "==> Marking \"$CERT_NAME\" trusted for Code Signing (macOS may prompt for your password)"
security add-trusted-cert -p codeSign -k "$KEYCHAIN" "$CRT" >/dev/null 2>&1 || true

security find-identity -v -p codesigning "$KEYCHAIN" | grep -F "\"$CERT_NAME\"" || \
  echo "Finish trusting \"$CERT_NAME\" once in Keychain Access -> Certificates -> Trust -> Code Signing -> Always Trust."
