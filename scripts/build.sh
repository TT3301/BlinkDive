#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product BlinkDive
bin_dir="$(swift build -c release --show-bin-path)"
app="dist/BlinkDive.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/BlinkDive.icns Resources/BlinkDiveTemplate{,@2x}.png "$app/Contents/Resources/"
cp -R Resources/Earlybird "$app/Contents/Resources/"
cp LICENSE NOTICE "$app/Contents/Resources/"
cp "$bin_dir/BlinkDive" "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")
echo "BlinkDive (Build $build) at $app"
