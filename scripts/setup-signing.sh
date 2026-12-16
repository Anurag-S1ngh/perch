#!/usr/bin/env bash
# One-time setup: creates a self-signed "Perch Developer" code-signing
# certificate in a dedicated keychain, so rebuilt copies of Perch keep their
# macOS permissions. Safe to re-run (it replaces the old certificate, after
# which permissions need granting once more).
set -euo pipefail

SUP="$HOME/Library/Application Support/Perch"
PASSFILE="$SUP/signing-keychain.pass"
KEYCHAIN="$HOME/Library/Keychains/perch-signing.keychain-db"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$SUP"; chmod 700 "$SUP"
openssl rand -hex 24 > "$PASSFILE"; chmod 600 "$PASSFILE"
PW="$(cat "$PASSFILE")"

security delete-keychain "$KEYCHAIN" 2>/dev/null || true
security create-keychain -p "$PW" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"   # never auto-lock
security unlock-keychain -p "$PW" "$KEYCHAIN"

openssl req -x509 -newkey rsa:2048 -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -days 3650 -nodes \
  -subj "/CN=Perch Developer" \
  -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null
P12PASS="$(openssl rand -hex 12)"
openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "Perch Developer" \
  -out "$WORK/perch.p12" -passout "pass:$P12PASS" -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1
security import "$WORK/perch.p12" -k "$KEYCHAIN" -P "$P12PASS" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PW" "$KEYCHAIN" >/dev/null

EXISTING=$(security list-keychains -d user | tr -d '"' | xargs)
case "$EXISTING" in *perch-signing*) ;; *) security list-keychains -d user -s $EXISTING "$KEYCHAIN" ;; esac

echo "Done. scripts/build-app.sh will now sign with 'Perch Developer'."
