#!/bin/bash
# Creates a self-signed code signing certificate, "b-organised Local Signing", in your login keychain.
# Run once. build-app.sh then signs every build with it, so each build has the same identity
# and macOS keeps the app's permissions (microphone, speech recognition) instead of asking again.
# Free; nothing leaves this Mac. To undo: delete the certificate in Keychain Access.
set -euo pipefail
cd "$(dirname "$0")"
[ -f .build-local ] && . ./.build-local
NAME="${IDENTITY:-b-organised Local Signing}"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
  echo "\"$NAME\" already exists."; exit 0
fi
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASS=$(openssl rand -hex 12)
# -legacy keeps the bundle readable by `security` when openssl is OpenSSL 3 (Homebrew); macOS's own LibreSSL lacks it.
openssl pkcs12 -export -legacy -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/cert.p12" -passout "pass:$PASS" 2>/dev/null \
|| openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/cert.p12" -passout "pass:$PASS"
security import "$TMP/cert.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign
echo "Created \"$NAME\". Rebuild with: bash build-app.sh"
