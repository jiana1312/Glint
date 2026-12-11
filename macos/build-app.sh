#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
PACKAGE="$ROOT/macos"
APP="$ROOT/build/Glint.app"
DERIVED_DATA="$PACKAGE/.build/xcode"
KEYCHAIN="$HOME/Library/Keychains/screensage-signing.keychain-db"
KEYCHAIN_PASSWORD="screensage-local"
IDENTITY="${SCREENSAGE_SIGN_ID:-ScreenSage Local Signing}"
cd "$PACKAGE"
xcodebuild build \
    -quiet \
    -scheme Glint \
    -configuration Release \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$DERIVED_DATA" \
    -skipMacroValidation \
    -skipPackagePluginValidation \
    -IDEPackageEnablePrebuilts=NO
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$DERIVED_DATA/Build/Products/Release/Glint" "$APP/Contents/MacOS/Glint"
cp -R "$DERIVED_DATA/Build/Products/Release/"*.bundle "$APP/Contents/Resources/"
cp "$PACKAGE/Resources/Info.plist" "$APP/Contents/Info.plist"

# A stable signature keeps Input Monitoring, Microphone, Speech Recognition, and
# Screen Recording grants valid across rebuilds. Ad-hoc falls back to a new cdhash
# each build, which macOS treats as a different app and silently un-approves.
# The local identity is self-signed, so it is not in the "valid" (-v) list;
# look it up in its own keychain instead.
if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "$IDENTITY"; then
    security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null 2>&1 || true
    codesign --force --deep --keychain "$KEYCHAIN" --sign "$IDENTITY" "$APP"
else
    echo "Warning: '$IDENTITY' not found; falling back to ad-hoc signing."
    echo "Run ./macos/setup-signing-identity.sh once to make permissions persist."
    codesign --force --deep --sign - "$APP"
fi

printf 'Built %s\n' "$APP"
codesign -dr - "$APP" 2>&1 | tail -1
