#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIG="${1:-release}"
PRODUCT="SmartSticky"
APP="$ROOT/artifacts/$PRODUCT.app"

echo "Building $PRODUCT ($CONFIG)…"
swift build -c "$CONFIG" --product "$PRODUCT"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

echo "Assembling ${APP}…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$PRODUCT" "$APP/Contents/MacOS/$PRODUCT"
chmod 755 "$APP/Contents/MacOS/$PRODUCT"
cp "$ROOT/Support/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

if [ -f "$ROOT/Support/AppIcon.icns" ]; then
    cp "$ROOT/Support/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
fi

# mathjs + the deterministic evaluation layer live in Contents/Resources.
# (The app avoids SwiftPM resource bundles at the .app root, which would
# otherwise make the code signature invalid.)
cp "$ROOT/Sources/SmartStickyCore/Resources/mathjs.browser.js" "$APP/Contents/Resources/"
cp "$ROOT/Sources/SmartStickyCore/Resources/engine.js" "$APP/Contents/Resources/"
cp -R "$ROOT/Sources/SmartStickyCore/Resources/licenses" "$APP/Contents/Resources/licenses"

plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "Signing ad-hoc…"
codesign --force --deep --sign - "$APP" >/dev/null
codesign --verify --deep --strict --verbose=1 "$APP"

echo "Built: $APP"
