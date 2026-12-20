#!/bin/bash
# Builds Brisa.app (menu bar app + brisad + brisa CLI) and a zip for distribution.
#   ./scripts/build-app.sh            # Apple Silicon (arm64)
#   UNIVERSAL=1 ./scripts/build-app.sh  # arm64 + x86_64
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="$(grep -o 'current = "[^"]*"' Sources/BrisaKit/Models.swift | cut -d'"' -f2)"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

ARCH_FLAGS=(--arch arm64)
if [[ "${UNIVERSAL:-0}" == "1" ]]; then ARCH_FLAGS=(--arch arm64 --arch x86_64); fi

swift build -c release "${ARCH_FLAGS[@]}"
BIN="$(swift build -c release "${ARCH_FLAGS[@]}" --show-bin-path)"

APP="build/Brisa.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN/BrisaApp" "$APP/Contents/MacOS/Brisa"
cp "$BIN/brisad" "$APP/Contents/MacOS/brisad"
cp "$BIN/brisa" "$APP/Contents/MacOS/brisa"
cp scripts/install-helper.sh scripts/uninstall-helper.sh "$APP/Contents/Resources/"
chmod +x "$APP/Contents/Resources/"*.sh
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" packaging/Info.plist > "$APP/Contents/Info.plist"

# Ad-hoc signature (free; no Apple Developer account needed).
codesign --force --sign - "$APP/Contents/MacOS/brisad"
codesign --force --sign - "$APP/Contents/MacOS/brisa"
codesign --force --sign - "$APP"

(cd build && ditto -c -k --keepParent Brisa.app "Brisa-$VERSION.zip")
echo "✓ build/Brisa.app"
echo "✓ build/Brisa-$VERSION.zip"
