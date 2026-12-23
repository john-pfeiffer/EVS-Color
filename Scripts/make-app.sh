#!/bin/bash
# Builds a release binary and assembles "build/EVS Color.app" (plus build/EVS-Color.zip).
# Needs the Swift toolchain that ships with Xcode or the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
swift build -c "$CONFIG" --product EVSColor
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="build/EVS Color.app"
rm -rf "$APP" build/EVS-Color.zip
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/EVSColor" "$APP/Contents/MacOS/EVSColor"
cp Packaging/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# App icon: build an .icns from the 1024px master if one is checked in.
if [ -f Packaging/AppIcon.png ]; then
  ICONSET="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Packaging/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" Packaging/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

# Ad-hoc signature so the binary runs on Apple Silicon.
codesign --force --sign - "$APP"

(cd build && ditto -c -k --keepParent "EVS Color.app" EVS-Color.zip)
echo "Built $APP"
