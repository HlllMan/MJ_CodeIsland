#!/bin/bash
# Build this fork into an app bundle with the command-line tools alone.
#
# build.sh needs Xcode (actool for the icon, two architectures). This one
# builds arm64 only and takes the compiled icon from an installed copy of
# the app, so it runs where only the command-line tools are installed.
#
#   scripts/build-local.sh [/Applications/CodeIsland.app]
set -euo pipefail

cd "$(dirname "$0")/.."

ICON_SOURCE_APP="${1:-/Applications/CodeIsland.app}"
APP_NAME="CodeIsland"
OUT_DIR=".build/local"
APP_BUNDLE="$OUT_DIR/$APP_NAME.app"
BIN_DIR=".build/arm64-apple-macosx/release"

for f in Assets.car AppIcon.icns; do
    if [ ! -f "$ICON_SOURCE_APP/Contents/Resources/$f" ]; then
        echo "Missing $f in $ICON_SOURCE_APP; pass an installed CodeIsland.app" >&2
        exit 1
    fi
done

swift build -c release --arch arm64

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Helpers" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$BIN_DIR/codeisland-bridge" "$APP_BUNDLE/Contents/Helpers/codeisland-bridge"
cp Info.plist "$APP_BUNDLE/Contents/Info.plist"
cp "$ICON_SOURCE_APP/Contents/Resources/Assets.car" "$APP_BUNDLE/Contents/Resources/"
cp "$ICON_SOURCE_APP/Contents/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/"
cp -R "$BIN_DIR/${APP_NAME}_${APP_NAME}.bundle" "$APP_BUNDLE/Contents/Resources/"

# Ad-hoc: no Developer ID here. macOS asks again for the permissions the
# signed build had (Accessibility, Automation).
codesign --force --options runtime --sign - "$APP_BUNDLE/Contents/Helpers/codeisland-bridge"
codesign --force --options runtime --sign - --entitlements CodeIsland.entitlements "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Built: $APP_BUNDLE"
