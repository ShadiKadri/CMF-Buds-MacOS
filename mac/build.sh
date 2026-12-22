#!/bin/zsh
# Builds Buds Deck.app into ./build and (with --install) copies it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Buds Deck.app"
SDK=$(xcrun --sdk macosx --show-sdk-path)
ARCH=$(uname -m)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

xcrun swiftc -swift-version 5 -O \
  -sdk "$SDK" -target "$ARCH-apple-macos14.0" \
  -framework IOBluetooth -framework SwiftUI -framework AppKit \
  Shared/*.swift App/*.swift \
  -o "$APP/Contents/MacOS/BudsDeck"

cp App/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --timestamp=none "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  pkill -x BudsDeck 2>/dev/null && sleep 2 || true
  rm -rf ~/Applications/"Buds Deck.app"
  cp -R "$APP" ~/Applications/
  touch ~/Applications/"Buds Deck.app"   # make Finder pick up the new icon
  echo "Installed to ~/Applications/Buds Deck.app"
  open ~/Applications/"Buds Deck.app"
fi
