#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
PACKAGE="$ROOT/macos"
APP="$ROOT/build/ScreenSage.app"

swift build --package-path "$PACKAGE" -c release
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$PACKAGE/.build/release/ScreenSage" "$APP/Contents/MacOS/ScreenSage"
cp "$PACKAGE/Resources/Info.plist" "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP"
printf 'Built %s\n' "$APP"
