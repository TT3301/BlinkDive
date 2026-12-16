#!/usr/bin/env bash
# Build the owner-signed development pair. Both artifacts need re-signing.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$root/BlinkDive.ipa}"
runnerOut="${out%.ipa}-Runner.ipa"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export CFLAGS_aarch64_apple_ios="-miphoneos-version-min=17.0"
rustup target add aarch64-apple-ios
cargo build --manifest-path "$root/iOS/DeviceHost/Cargo.toml" --locked --target aarch64-apple-ios --release
xcodebuild -project "$root/iOS/BlinkDive.xcodeproj" -scheme BlinkDiveiOS \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$work/Derived" CODE_SIGNING_ALLOWED=NO build-for-testing
products="$work/Derived/Build/Products/Release-iphoneos"
mkdir -p "$work/main/Payload" "$work/test/Payload"
app="$work/main/Payload/BlinkDive.app"
runner="$work/test/Payload/BlinkDiveUITests-Runner.app"
ditto "$products/BlinkDive.app" "$app"
ditto "$products/BlinkDiveUITests-Runner.app" "$runner"
# The developer image supplies XCTest. Do not bundle Apple's development libraries.
if [[ -d "$runner/Frameworks" ]]; then mv "$runner/Frameworks" "$work/DeveloperFrameworks"; fi
symbols="$runner/PlugIns/BlinkDiveUITests.xctest.dSYM"
if [[ -d "$symbols" ]]; then mv "$symbols" "$work/RunnerSymbols"; fi
# Use the same version in the two icons and retain Xcode's executable names.
for key in CFBundleShortVersionString CFBundleVersion MinimumOSVersion; do
  value=$(/usr/libexec/PlistBuddy -c "Print :$key" "$app/Info.plist")
  plutil -replace "$key" -string "$value" "$runner/Info.plist"
done
plutil -insert CFBundleDisplayName -string 'BlinkDive Runner' "$runner/Info.plist" 2>/dev/null || plutil -replace CFBundleDisplayName -string 'BlinkDive Runner' "$runner/Info.plist"
test -f "$app/default.metallib"
for bundle in "$app/PlugIns/BlinkDiveWidgets.appex" "$app" "$runner/PlugIns/BlinkDiveUITests.xctest" "$runner"; do
  plutil -lint "$bundle/Info.plist"
  exe=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$bundle/Info.plist")
  xcrun lipo "$bundle/$exe" -verify_arch arm64
  xcrun vtool -show-build "$bundle/$exe"
  for nested in "$bundle"/Frameworks/*.framework "$bundle"/Frameworks/*.dylib; do
    if [[ -e "$nested" ]]; then codesign --force --sign - --timestamp=none "$nested"; fi
  done
  codesign --force --sign - --timestamp=none "$bundle"
  codesign --verify --strict "$bundle"
done
codesign --verify --deep --strict "$app"
ditto -c -k --norsrc --keepParent "$work/main/Payload" "$out"
ditto -c -k --norsrc --keepParent "$work/test/Payload" "$runnerOut"
unzip -tq "$out"
unzip -tq "$runnerOut"
shasum -a 256 "$out" "$runnerOut"
