#!/bin/bash
# Billable Timer installer
# Builds the app on this Mac, installs it in Applications, and starts it.
# Run from Terminal:   bash "Install Billable Timer.command"
# (or right-click the file in Finder -> Open)
set -e
cd "$(dirname "$0")"

echo ""
echo "=== Installing Billable Timer ==="
echo ""

# 1. Need Apple's command line tools (free) to compile
if ! xcode-select -p >/dev/null 2>&1; then
  echo "Apple's Command Line Tools are needed (one-time, free)."
  echo "A macOS window will open: click Install, wait until it finishes,"
  echo "then run this installer again."
  xcode-select --install || true
  exit 1
fi

BUILD="$(mktemp -d)"
APP="$BUILD/BillableTimer.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"

# 2. Compile
echo "-> Compiling (takes ~30 seconds)…"
swiftc -O -swift-version 5 main.swift Invoices.swift -o "$APP/Contents/MacOS/BillableTimer" \
  -framework Cocoa -framework SwiftUI -framework ServiceManagement -framework CoreAudio

# 3. App icon
echo "-> Adding icon…"
ICONSET="$BUILD/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s icon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# 4. Sign locally (ad-hoc) so macOS will run it
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

# 5. Install into Applications (falls back to ~/Applications if not allowed)
pkill -x BillableTimer >/dev/null 2>&1 || true
sleep 1
DEST="/Applications"
if ! ( rm -rf "$DEST/BillableTimer.app" && ditto "$APP" "$DEST/BillableTimer.app" ) 2>/dev/null; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
  rm -rf "$DEST/BillableTimer.app"
  ditto "$APP" "$DEST/BillableTimer.app"
fi
xattr -dr com.apple.quarantine "$DEST/BillableTimer.app" 2>/dev/null || true
rm -rf "$BUILD"

# 6. Launch
open "$DEST/BillableTimer.app"

echo ""
echo "Done! Billable Timer is installed in $DEST"
echo "  • Look for the ⏱ timer in your menu bar (top right)."
echo "  • The Dashboard window opens automatically; reopen it from the menu bar (⌘D)."
echo "  • It starts by itself when you log in (switch off in the menu: 'Start at login')."
echo ""
