#!/usr/bin/env bash
# Creates a device payload for a sideloading tool. The ad hoc signature checks
# bundle integrity only. The installer must provision and sign for the device.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$root/BlinkDive.ipa}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
xcodebuild -project "$root/iOS/BlinkDive.xcodeproj" -scheme BlinkDiveiOS \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$work/Derived" CODE_SIGNING_ALLOWED=NO build
mkdir "$work/Payload"
app="$work/Payload/BlinkDive.app"
ditto "$work/Derived/Build/Products/Release-iphoneos/BlinkDive.app" "$app"
widget="$app/PlugIns/BlinkDiveWidgets.appex"
for bundle in "$widget" "$app"; do
  plutil -lint "$bundle/Info.plist"
  exe=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$bundle/Info.plist")
  xcrun lipo -verify_arch arm64 "$bundle/$exe"
  xcrun vtool -show-build "$bundle/$exe"
  for nested in "$bundle"/Frameworks/*.framework "$bundle"/Frameworks/*.dylib; do
    if [[ -e "$nested" ]]; then codesign --force --sign - --timestamp=none "$nested"; fi
  done
  codesign --force --sign - --timestamp=none "$bundle"
  codesign --verify --strict "$bundle"
done
codesign --verify --deep --strict "$app"
test -f "$app/default.metallib"
ditto -c -k --norsrc --keepParent "$work/Payload" "$out"
unzip -tq "$out"
shasum -a 256 "$out"
