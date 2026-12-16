#!/usr/bin/env bash
# Builds Perch.app into ./build. Usage: scripts/build-app.sh [release|debug]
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

# Sign with the local "Perch Developer" certificate when it exists: a stable
# identity means macOS keeps Perch's permissions (Calendar, Accessibility,
# Bluetooth, Keychain…) across rebuilds. It lives in its own keychain
# (perch-signing) with a random password, so signing never prompts and the
# login keychain isn't involved. Falls back to ad-hoc signing.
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
