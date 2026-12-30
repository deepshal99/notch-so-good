#!/bin/bash
# Builds a universal (arm64 + x86_64) NotchSoGood.app bundle for distribution.
# Output: NotchSoGood.app ready for zipping and uploading to GitHub Releases.
set -eo pipefail

APP_NAME="NotchSoGood"
APP_BUNDLE="$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
FRAMEWORKS="$CONTENTS/Frameworks"

BOLD='\033[1m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
DIM='\033[2m'
RESET='\033[0m'

echo ""
echo -e "${BOLD}Building universal binary...${RESET}"
echo ""

SLICES=$(mktemp -d)
trap 'rm -rf "$SLICES"' EXIT

# One slice. A failed build stops here: the binary from last time is still in
# .build, and must never be shipped in place of the one that didn't compile.
build_slice() {
    echo -e "  ${CYAN}Building $1...${RESET}"
    if ! swift build -c release --arch "$1" > "$SLICES/$1.log" 2>&1; then
        grep -E "error:" "$SLICES/$1.log" || tail -20 "$SLICES/$1.log"
        echo "Error: $1 build failed"
        exit 1
    fi
    cp "$(swift build -c release --arch "$1" --show-bin-path 2>/dev/null | tail -1)/$APP_NAME" "$SLICES/$1"
    echo -e "  ${GREEN}✓${RESET} $1"
}
build_slice arm64
build_slice x86_64

# Create universal binary
echo -e "  ${CYAN}Creating universal binary...${RESET}"
UNIVERSAL_BIN=".build/universal/$APP_NAME"
mkdir -p .build/universal
lipo -create "$SLICES/arm64" "$SLICES/x86_64" -output "$UNIVERSAL_BIN"
echo -e "  ${GREEN}✓${RESET} Universal ($(lipo -info "$UNIVERSAL_BIN" 2>&1 | sed 's/.*: //'))"

# Assemble .app bundle
echo ""
echo -e "  ${CYAN}Assembling app bundle...${RESET}"
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS" "$RESOURCES" "$FRAMEWORKS"

cp "$UNIVERSAL_BIN" "$MACOS/$APP_NAME"
cp "NotchSoGood/Info.plist" "$CONTENTS/Info.plist"

# Hook installers + the shared Python bridge. The Codex installer used to be
# missing here, so universal builds silently shipped without Codex support.
for f in install-hooks.sh install-codex-hooks.sh install-gemini-hooks.sh python.sh agent_hooks.py hook.py; do
    cp "HookInstaller/$f" "$RESOURCES/$f"
    chmod +x "$RESOURCES/$f"
done

if [ -f "AppIcon.icns" ]; then
    cp "AppIcon.icns" "$RESOURCES/AppIcon.icns"
fi

# Embed Sparkle.framework
SPARKLE_FW=$(find .build/artifacts -name "Sparkle.framework" -path "*/macos*" -print -quit 2>/dev/null || true)
if [ -n "$SPARKLE_FW" ]; then
    cp -R "$SPARKLE_FW" "$FRAMEWORKS/"
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS/$APP_NAME" 2>/dev/null || true
    echo -e "  ${GREEN}✓${RESET} Sparkle.framework embedded"
else
    # The app links it: without it, it wouldn't even open.
    echo "Error: Sparkle.framework not found in .build/artifacts"
    exit 1
fi

# Anonymous counts (see Telemetry.swift): only when a key is provided.
if [ -n "$APTABASE_APP_KEY" ]; then
    plutil -replace AptabaseAppKey -string "$APTABASE_APP_KEY" "$CONTENTS/Info.plist"
    echo -e "  ${GREEN}✓${RESET} Analytics key set"
fi

# Sign. Releases use the Notch So Good release certificate (RELEASE_IDENTITY,
# a SHA-1 hash): one stable identity, so macOS keeps Accessibility granted
# across updates and Sparkle sees every update as the same app. Without it the
# build is ad-hoc signed, which is fine for trying things locally.
IDENTITY="${RELEASE_IDENTITY:--}"
codesign --force --deep --sign "$IDENTITY" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"
echo -e "  ${GREEN}✓${RESET} Signed ($([ "$IDENTITY" = "-" ] && echo ad-hoc || echo release certificate))"

xattr -cr "$APP_BUNDLE" 2>/dev/null || true

echo -e "  ${GREEN}✓${RESET} App bundle ready"

# Create distributable zip
VERSION=$(plutil -extract CFBundleShortVersionString raw "NotchSoGood/Info.plist" 2>/dev/null || echo "dev")
ZIP_NAME="NotchSoGood-${VERSION}.zip"
rm -f "$ZIP_NAME"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_NAME"
echo ""
echo -e "${BOLD}${GREEN}Done!${RESET} ${ZIP_NAME} ($(du -h "$ZIP_NAME" | cut -f1 | xargs))"
echo -e "${DIM}Upload this to GitHub Releases for distribution.${RESET}"
echo ""
