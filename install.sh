#!/bin/bash
# Build Notch So Good from source and install it to /Applications.
#   bash install.sh
# Needs the Xcode Command Line Tools (xcode-select --install).
set -e
cd "$(dirname "$0")"
APP="/Applications/NotchSoGood.app"

command -v swift >/dev/null || { echo "Swift not found. Run: xcode-select --install"; exit 1; }

echo "Building…"
LOG=$(mktemp)
trap 'rm -f "$LOG"' EXIT
bash build-app.sh > "$LOG" 2>&1 || { tail -30 "$LOG"; echo "The build failed, so nothing was installed."; exit 1; }
pkill -x NotchSoGood 2>/dev/null && sleep 1 || true
# In place before the old one goes, so a failed copy leaves what you had.
STAGED="/Applications/.NotchSoGood-new-$$.app"
trap 'rm -rf "$LOG" "$STAGED"' EXIT
ditto NotchSoGood.app "$STAGED"
rm -rf "/Applications/Notch So Good.app" "$APP"
mv "$STAGED" "$APP"
rm -f "$HOME/Library/LaunchAgents/com.notchsogood.app.plist"
open "$APP"
echo "Installed to $APP. The app sets up its hooks on first launch."
