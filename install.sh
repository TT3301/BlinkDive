#!/usr/bin/env bash
# BlinkDive one-line installer for macOS.
#
#   curl -fsSL https://raw.githubusercontent.com/byte271/BlinkDive/main/install.sh | bash
#
# Clones the repository, builds the app, installs it into /Applications
# and launches it. Re-running the script updates an existing installation.
set -euo pipefail

REPO="https://github.com/byte271/BlinkDive.git"
DEST="${BLINKDIVE_HOME:-$HOME/BlinkDive}"
APP="BlinkDive.app"

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m  ✓\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m  !\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

ask() {
  # ask <question>; returns 0 for yes. Defaults to yes on Enter.
  local question="$1"
  if [[ ! -t 0 ]]; then return 0; fi
  printf '\033[1m%s\033[0m [Y/n] ' "$question"
  local answer
  read -r answer </dev/tty 2>/dev/null || answer=""
  case "$answer" in n|N|no|No) return 1 ;; *) return 0 ;; esac
}

say "BlinkDive installer"

# --- Requirements -----------------------------------------------------------
[[ "$(uname)" == "Darwin" ]] || die "This installer is for macOS. See Windows/README.md or iOS/README.md for other platforms."
macos_version="$(sw_vers -productVersion)"
major="${macos_version%%.*}"
[[ "$major" -ge 14 ]] || die "macOS 14 or later is required (you have $macos_version)."
ok "macOS $macos_version"

command -v git >/dev/null || die "git is missing. Install the Xcode Command Line Tools with: xcode-select --install"
if ! command -v swift >/dev/null; then
  warn "Swift toolchain not found."
  die "Install Xcode 15 or later from the App Store, then run this installer again."
fi
ok "Swift $(swift --version 2>/dev/null | awk 'NR==1{print $4}')"

# --- Clone or update --------------------------------------------------------
if [[ -d "$DEST/.git" ]]; then
  say "Updating existing checkout in $DEST"
  if [[ -n "$(git -C "$DEST" status --porcelain)" ]]; then
    die "Local changes in $DEST would be overwritten. Commit or stash them, or set BLINKDIVE_HOME to a fresh directory."
  fi
  git -C "$DEST" fetch --quiet origin
  if ! git -C "$DEST" merge --ff-only --quiet origin/main; then
    die "Could not fast-forward $DEST to origin/main. Resolve the local branch, or set BLINKDIVE_HOME to a fresh directory."
  fi
  ok "Updated to $(git -C "$DEST" log -1 --format='%h %s')"
else
  say "Cloning BlinkDive into $DEST"
  git clone --depth 50 --quiet "$REPO" "$DEST"
  ok "Cloned $(git -C "$DEST" log -1 --format='%h')"
fi

# --- Build ------------------------------------------------------------------
say "Building BlinkDive (first build takes a few minutes)"
(cd "$DEST" && ./scripts/build.sh)
ok "Build passed strict signature verification"

# --- Install ----------------------------------------------------------------
install_app() {
  rm -rf "/Applications/$APP"
  cp -R "$DEST/dist/$APP" "/Applications/$APP"
}
if [[ -d "/Applications/$APP" ]]; then
  warn "An existing BlinkDive copy in /Applications will be replaced."
fi
if ask "Install BlinkDive into /Applications?"; then
  if install_app 2>/dev/null; then
    ok "Installed to /Applications/$APP"
  else
    warn "Could not write to /Applications. Trying with administrator rights…"
    sudo rm -rf "/Applications/$APP"
    sudo cp -R "$DEST/dist/$APP" "/Applications/$APP"
    ok "Installed to /Applications/$APP"
  fi
else
  say "Skipped /Applications install. The app is at $DEST/dist/$APP"
fi

# --- Launch -----------------------------------------------------------------
if ask "Launch BlinkDive now?"; then
  open "/Applications/$APP" 2>/dev/null || open "$DEST/dist/$APP"
  ok "BlinkDive is starting in the menu bar"
fi

cat <<'EOF'

  ╭──────────────────────────────────────────────────────────╮
  │                                                          │
  │   Welcome to BlinkDive — control your desktop with       │
  │   a sentence.                                            │
  │                                                          │
  │   This is a beta build. Direct commands run on your      │
  │   Mac; nothing leaves the device unless you connect      │
  │   a model yourself.                                      │
  │                                                          │
  │   First run:                                             │
  │   1. Click the bird icon in the menu bar.                │
  │   2. Grant Accessibility and Screen Recording when       │
  │      macOS asks, then reopen the app.                    │
  │   3. Type  Find Settings  and press Return.              │
  │                                                          │
  │   ⌃⌥ Space shows or hides the bar · ⌘D dictates ·        │
  │   Esc stops.                                             │
  │                                                          │
  ╰──────────────────────────────────────────────────────────╯

EOF
