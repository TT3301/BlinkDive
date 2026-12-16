#!/usr/bin/env bash
# Install development-signed builds directly from the owner's Xcode account.
set -euo pipefail
if [[ $# != 2 || ! $1 =~ ^[A-Z0-9]{10}$ || ! $2 =~ ^[A-Fa-f0-9-]{20,50}$ ]]; then
  echo "Usage: bash scripts/ios-install.sh TEAM_ID IPHONE_UDID" >&2
  echo "Use the team in Xcode and the Identifier in Window > Devices and Simulators." >&2
  exit 2
fi
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root/iOS"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export CFLAGS_aarch64_apple_ios="-miphoneos-version-min=17.0"
rustup target add aarch64-apple-ios
cargo build --locked --manifest-path DeviceHost/Cargo.toml --target aarch64-apple-ios --release
xcodebuild -project BlinkDive.xcodeproj -scheme BlinkDiveiOS -configuration Release \
  -destination "platform=iOS,id=$2" -derivedDataPath "$work/Derived" \
  -allowProvisioningUpdates DEVELOPMENT_TEAM="$1" CODE_SIGN_STYLE=Automatic build-for-testing
products="$work/Derived/Build/Products/Release-iphoneos"
for item in BlinkDive BlinkDiveUITests-Runner; do
  path="$products/$item.app"
  test -s "$path/embedded.mobileprovision"
  codesign --verify --strict "$path"
  codesign -dv --verbose=4 "$path" 2>&1 | grep -Fx "TeamIdentifier=$1"
done
test -s "$products/BlinkDiveUITests-Runner.app/PlugIns/BlinkDiveUITests.xctest/BlinkDiveUITests"
for item in BlinkDiveUITests-Runner BlinkDive; do
  xcrun devicectl device install app --device "$2" "$products/$item.app"
done
echo "Installed. Launch BlinkDive, then go to iPhone tasks > Device setup."
