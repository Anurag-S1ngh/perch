#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="build/Perch.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Perch" "$APP/Contents/MacOS/Perch"
cp Resources/Info.plist "$APP/Contents/Info.plist"

IDENTITY="Perch Developer"
KEYCHAIN="$HOME/Library/Keychains/perch-signing.keychain-db"
PASSFILE="$HOME/Library/Application Support/Perch/signing-keychain.pass"
if [[ -f "$KEYCHAIN" && -f "$PASSFILE" ]]; then
  security unlock-keychain -p "$(cat "$PASSFILE")" "$KEYCHAIN"
  codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" "$APP"
else
  echo "note: '$IDENTITY' certificate not found; ad-hoc signing (permissions reset on every rebuild)"
  codesign --force --sign - "$APP"
fi

echo "Built $APP"
