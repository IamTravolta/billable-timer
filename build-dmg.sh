#!/bin/bash
# Builds BillableTimer.app and packs it into BillableTimer.dmg (drag-to-Applications installer).
set -e
cd "$(dirname "$0")"

OUT="build"
APP="$OUT/BillableTimer.app"
rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
if [ -n "$BUILD_NUMBER" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
fi

echo "-> Compiling"
swiftc -O -swift-version 5 -target arm64-apple-macos12.0 main.swift Invoices.swift -o "$OUT/BillableTimer-arm64" \
  -framework Cocoa -framework SwiftUI -framework ServiceManagement -framework CoreAudio
swiftc -O -swift-version 5 -target x86_64-apple-macos12.0 main.swift Invoices.swift -o "$OUT/BillableTimer-x86_64" \
  -framework Cocoa -framework SwiftUI -framework ServiceManagement -framework CoreAudio
lipo -create "$OUT/BillableTimer-arm64" "$OUT/BillableTimer-x86_64" -output "$APP/Contents/MacOS/BillableTimer"
rm "$OUT/BillableTimer-arm64" "$OUT/BillableTimer-x86_64"

echo "-> Icon"
ICONSET="$OUT/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s icon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

echo "-> Signing (ad-hoc)"
codesign --force --deep --sign - "$APP"

echo "-> Disk image"
STAGE="$OUT/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Billable Timer" -srcfolder "$STAGE" -ov -format UDZO "$OUT/BillableTimer.dmg"
rm -rf "$STAGE"

echo "Done: $OUT/BillableTimer.dmg"
