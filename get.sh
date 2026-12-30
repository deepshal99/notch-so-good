#!/bin/bash
# Notch So Good — one-line installer
#   curl -fsSL https://raw.githubusercontent.com/deepshal99/notch-so-good/main/get.sh | bash
#
# Downloads the latest release, installs it to /Applications and opens it. The
# app sets up its agent hooks and Open at Login itself, and updates itself from
# then on.
set -eo pipefail

REPO="deepshal99/notch-so-good"
APP="/Applications/NotchSoGood.app"
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

BOLD='\033[1m'; DIM='\033[2m'; GREEN='\033[0;32m'; RED='\033[0;31m'; RESET='\033[0m'

echo ""
echo -e "${BOLD}  Notch So Good${RESET} ${DIM}· a tiny coworker in your notch${RESET}"
echo ""

echo -e "  ${DIM}Finding the latest release…${RESET}"
RELEASE="$TMP_DIR/release.json"
curl -fsSL -o "$RELEASE" "https://api.github.com/repos/$REPO/releases/latest" || true
TAG=$(plutil -extract tag_name raw -o - "$RELEASE" 2>/dev/null || true)
URL=""
for i in 0 1 2 3 4 5; do
    NAME=$(plutil -extract "assets.$i.name" raw -o - "$RELEASE" 2>/dev/null) || break
    case "$NAME" in
        NotchSoGood-*.zip) URL=$(plutil -extract "assets.$i.browser_download_url" raw -o - "$RELEASE"); break ;;
    esac
done
if [ -z "$URL" ]; then
    echo -e "  ${RED}Couldn't find a download.${RESET} Try again in a minute, or: brew install --cask deepshal99/tap/notch-so-good"
    exit 1
fi

echo -e "  ${DIM}Downloading ${TAG}…${RESET}"
curl -fsSL -o "$TMP_DIR/app.zip" "$URL"
mkdir "$TMP_DIR/new"
ditto -xk "$TMP_DIR/app.zip" "$TMP_DIR/new"
NEW="$TMP_DIR/new/NotchSoGood.app"

# Only an app signed with the Notch So Good release certificate goes in: a
# broken download, or one somebody swapped, stops here.
SIGNER='identifier "com.notchsogood.app" and certificate root = H"5a286731fbc829d46bbff9ac10fe938baa55b24e"'
if ! codesign --verify --deep --strict -R="$SIGNER" "$NEW" 2>/dev/null; then
    echo -e "  ${RED}That download isn't signed by Notch So Good, so nothing was installed.${RESET}"
    echo -e "  Try again, or tell us: https://github.com/$REPO/issues"
    exit 1
fi

# Not notarized (no Apple Developer account): clear the download flag so
# Gatekeeper opens it without the "unidentified developer" detour.
xattr -cr "$NEW" 2>/dev/null || true

# Copy it next to the old one first, then swap: if there's no room or no
# permission, the copy you have is still there.
STAGED="/Applications/.NotchSoGood-new-$$.app"
trap 'rm -rf "$TMP_DIR" "$STAGED"' EXIT
if ! ditto "$NEW" "$STAGED" 2>/dev/null; then
    echo -e "  ${RED}Couldn't write to /Applications.${RESET} Try: brew install --cask deepshal99/tap/notch-so-good"
    exit 1
fi
pkill -x NotchSoGood 2>/dev/null && sleep 1 || true
if [ -e "$APP" ] && ! mv "$APP" "$TMP_DIR/old.app" 2>/dev/null; then
    echo -e "  ${RED}Couldn't replace the copy in /Applications.${RESET} Move it to the Trash and run this again."
    open "$APP" || true
    exit 1
fi
mv "$STAGED" "$APP"
# The app's old name, from its first versions.
rm -rf "/Applications/Notch So Good.app"
# Installers before 4.7 added their own login item; the app manages that now.
rm -f "$HOME/Library/LaunchAgents/com.notchsogood.app.plist"

open "$APP"
echo -e "  ${GREEN}✓${RESET} Installed ${TAG}. Peek is in your notch."
echo -e "  ${DIM}Start a Claude Code or Codex session to see it work.${RESET}"
echo ""
