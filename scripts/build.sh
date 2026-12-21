#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Command Line Tools' MacOSX27.0 SDK lacks the SwiftUIMacros plugin shipped in Xcode;
# fall back to an installed MacOSX26.x SDK when building without full Xcode.
if [ -z "${SDKROOT:-}" ] && [ "$(xcode-select -p 2>/dev/null || true)" = "/Library/Developer/CommandLineTools" ]; then
  SDK_CANDIDATE="$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk 2>/dev/null | sort -V | tail -n 1 || true)"
  if [ -n "$SDK_CANDIDATE" ]; then
    export SDKROOT="$SDK_CANDIDATE"
  fi
fi
swift build -c release --product BlinkDive
bin_dir="$(swift build -c release --show-bin-path)"
app="dist/BlinkDive.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/BlinkDive.icns Resources/BlinkDiveTemplate{,@2x}.png "$app/Contents/Resources/"
if [ -f "iOS/App/Assets.xcassets/Bird.imageset/Bird.png" ]; then
  cp "iOS/App/Assets.xcassets/Bird.imageset/Bird.png" "$app/Contents/Resources/BirdMark.png"
fi
cp -R Resources/Earlybird "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/gpu-server"
cp scripts/gpu-server/install-instabox.sh scripts/gpu-server/server.py scripts/gpu-server/blinkdive-cli.py "$app/Contents/Resources/gpu-server/"
if [ -f scripts/gpu-server/requirements.txt ]; then
  cp scripts/gpu-server/requirements.txt "$app/Contents/Resources/gpu-server/"
fi
cp LICENSE NOTICE "$app/Contents/Resources/"
cp "$bin_dir/BlinkDive" "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
# Prefer a persistent code-signing certificate from Keychain when available so
# macOS TCC (Accessibility & Screen Recording) stays valid across rebuilds.
if [ -z "${SIGN_IDENTITY:-}" ]; then
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  DETECTED_ID="$(printf '%s\n' "$IDENTITIES" | awk -F'"' '/BlinkDive Dev/ { print $2; exit }')"
  if [ -z "$DETECTED_ID" ]; then
    DETECTED_ID="$(printf '%s\n' "$IDENTITIES" | awk -F'"' '/Developer ID Application|Apple Development|BlinkDive/ { print $2; exit }')"
  fi
  SIGN_IDENTITY="${DETECTED_ID:--}"
fi
codesign --force --sign "$SIGN_IDENTITY" "$app"
codesign --verify --strict "$app"
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")
echo "BlinkDive (Build $build) at $app [sign: $SIGN_IDENTITY]"
