#!/usr/bin/env bash
# BlinkDive for iPhone installer.
#
# Interactive:   bash scripts/ios-install.sh
# Non-interactive: bash scripts/ios-install.sh TEAM_ID IPHONE_UDID
#
# Builds the app and the automation Runner with your own Xcode development
# team and installs both on your connected iPhone.
set -euo pipefail

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m  ✓\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m  !\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

root="$(cd "$(dirname "$0")/.." && pwd)"

TEAM_ID="${1:-}"
UDID="${2:-}"

if [[ -n "$TEAM_ID" || -n "$UDID" ]]; then
  if [[ $# != 2 || ! $TEAM_ID =~ ^[A-Z0-9]{10}$ || ! $UDID =~ ^[A-Fa-f0-9-]{20,50}$ ]]; then
    echo "Usage: bash scripts/ios-install.sh [TEAM_ID IPHONE_UDID]" >&2
    exit 2
  fi
fi

say "BlinkDive for iPhone installer"

# --- Requirements -----------------------------------------------------------
command -v xcodebuild >/dev/null || die "Xcode 26 or later is required."
command -v rustup >/dev/null || die "rustup is required. Install it from https://rustup.rs and run this script again."
ok "Xcode and rustup found"

# --- Team ID ----------------------------------------------------------------
if [[ -z "$TEAM_ID" ]]; then
  teams="$(security find-certificate -a -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | grep -oE '[A-Z0-9]{10}' | head -1 || true)"
  if [[ -z "$teams" ]]; then
    teams="$(security find-certificate -a -c "Apple Development" -Z 2>/dev/null | grep -oE '"OU"<blob>="[A-Z0-9]{10}"' | grep -oE '[A-Z0-9]{10}' | head -1 || true)"
  fi
  echo
  echo "A development team signs the app onto your own iPhone. It is the"
  echo "10-character Team ID of the Apple account added in Xcode > Settings > Accounts."
  if [[ -n "$teams" ]]; then
    echo
    printf '\033[1mUse detected team %s?\033[0m [Y/n] ' "$teams"
    read -r answer </dev/tty 2>/dev/null || answer=""
    case "$answer" in n|N|no|No) teams="" ;; esac
  fi
  while [[ ! $teams =~ ^[A-Z0-9]{10}$ ]]; do
    printf '\033[1mEnter your 10-character Team ID:\033[0m '
    read -r teams </dev/tty 2>/dev/null || die "No Team ID supplied."
    teams="$(echo "$teams" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')"
  done
  TEAM_ID="$teams"
fi
ok "Team $TEAM_ID"

# --- Device -----------------------------------------------------------------
if [[ -z "$UDID" ]]; then
  say "Looking for a connected iPhone"
  devices="$(xcrun devicectl list devices 2>/dev/null | grep -iE 'iphone' || true)"
  if [[ -z "$devices" ]]; then
    echo "$devices"
    die "No iPhone found. Connect your iPhone by USB, unlock it, approve Trust, then run this script again."
  fi
  echo "$devices"
  echo
  UDID="$(xcrun devicectl list devices -j /dev/stdout 2>/dev/null | python3 -c '
import json,sys
try:
    data=json.load(sys.stdin)
except Exception:
    sys.exit(1)
devs=data.get("result",{}).get("devices",[])
phones=[d for d in devs if "iphone" in d.get("deviceType","").lower() or "iPhone" in d.get("hardwareProperties",{}).get("marketingName","")]
if phones:
    print(phones[0].get("identifier",""))
' 2>/dev/null || true)"
  if [[ -z "$UDID" ]]; then
    printf '\033[1mEnter the iPhone identifier from Window > Devices and Simulators:\033[0m '
    read -r UDID </dev/tty 2>/dev/null || die "No device identifier supplied."
    UDID="$(echo "$UDID" | tr -d '[:space:]')"
  fi
fi
[[ $UDID =~ ^[A-Fa-f0-9-]{20,50}$ ]] || die "Invalid device identifier: $UDID"
ok "iPhone $UDID"

cat <<EOF

The script will now build BlinkDive and its automation Runner with team
$TEAM_ID and install both on $UDID.
Developer Mode must be on under Privacy & Security on the iPhone.

EOF
printf '\033[1mContinue?\033[0m [Y/n] '
read -r answer </dev/tty 2>/dev/null || answer=""
case "$answer" in n|N|no|No) die "Cancelled." ;; esac

cd "$root/iOS"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export CFLAGS_aarch64_apple_ios="-miphoneos-version-min=17.0"
rustup target add aarch64-apple-ios

say "Building the device host library"
cargo build --locked --manifest-path DeviceHost/Cargo.toml --target aarch64-apple-ios --release
ok "Device host built"

say "Building and signing the app (this can take several minutes)"
xcodebuild -project BlinkDive.xcodeproj -scheme BlinkDiveiOS -configuration Release \
  -destination "platform=iOS,id=$UDID" -derivedDataPath "$work/Derived" \
  -allowProvisioningUpdates DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Automatic build-for-testing
products="$work/Derived/Build/Products/Release-iphoneos"
for item in BlinkDive BlinkDiveUITests-Runner; do
  path="$products/$item.app"
  test -s "$path/embedded.mobileprovision"
  codesign --verify --strict "$path"
  codesign -dv --verbose=4 "$path" 2>&1 | grep -Fx "TeamIdentifier=$TEAM_ID"
done
test -s "$products/BlinkDiveUITests-Runner.app/PlugIns/BlinkDiveUITests.xctest/BlinkDiveUITests"
ok "Both packages signed and verified"

say "Installing on the iPhone"
for item in BlinkDiveUITests-Runner BlinkDive; do
  xcrun devicectl device install app --device "$UDID" "$products/$item.app"
done
ok "Installed"

cat <<'EOF'

  ╭──────────────────────────────────────────────────────────╮
  │                                                          │
  │   Welcome to BlinkDive for iPhone (beta).                │
  │                                                          │
  │   Next steps on the phone:                               │
  │   1. Open BlinkDive and go to iPhone tasks > Device      │
  │      setup, then follow the pairing guide.               │
  │   2. Run "Open Settings and verify control" once.        │
  │   3. Try "Open Settings", "General", "About".            │
  │                                                          │
  │   The Runner grants deep control of your own device.     │
  │   Test only with non-sensitive tasks.                    │
  │                                                          │
  ╰──────────────────────────────────────────────────────────╯

EOF
