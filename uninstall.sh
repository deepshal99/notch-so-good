#!/bin/bash
# Uninstall Notch So Good: the app, its hooks and its settings. Your own hooks
# stay. Stands alone, so it also works straight from the web.
set -e

BOLD='\033[1m'; DIM='\033[2m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'; RESET='\033[0m'
APPS="${NSG_APPS:-/Applications}"        # (tests point these elsewhere)
SOCKETS="${NSG_SOCKETS:-/tmp}"
say() { echo -e "  ${GREEN}✓${RESET} $1"; }
warn() { echo -e "  ${YELLOW}!${RESET} $1"; }

echo ""
echo -e "${BOLD}  Uninstalling Notch So Good${RESET}"
echo ""

# Hooks first, while everything is still in place. Only entries that run our
# bridge (~/.notchsogood/hook.py) go; each file is swapped in whole, and a
# linked one stays a link.
CLEAN='
import json, os, sys, tempfile
path = sys.argv[1]
real = os.path.realpath(path)
with open(real, encoding="utf-8-sig") as f:
    doc = json.load(f)
hooks = doc.get("hooks") if isinstance(doc, dict) else None
ours = lambda h: isinstance(h, dict) and "notchsogood" in str(h.get("command", "")).lower()
for event in list(hooks) if isinstance(hooks, dict) else []:
    groups = hooks[event]
    if not isinstance(groups, list):
        continue
    kept = []
    for g in groups:
        inner = g.get("hooks") if isinstance(g, dict) else None
        if not isinstance(inner, list) or not any(map(ours, inner)):
            kept.append(g)
            continue
        rest = [h for h in inner if not ours(h)]
        if rest:
            kept.append(dict(g, hooks=rest))
    if kept or not groups:
        hooks[event] = kept
    else:
        del hooks[event]
if hooks == {}:
    del doc["hooks"]
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(real))
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write(json.dumps(doc, indent=2, ensure_ascii=False) + "\n")
os.chmod(tmp, os.stat(real).st_mode & 0o777)
os.replace(tmp, real)
'
LEFT=""
clean() {  # name, file
    [ -f "$2" ] && grep -qi "notchsogood" "$2" 2>/dev/null || return 0
    if python3 -c "$CLEAN" "$2" 2>/dev/null; then
        say "Removed the $1 hooks (yours were left alone)"
    else
        warn "Couldn't read $2. Remove its notchsogood lines by hand."
    fi
    grep -qi "notchsogood" "$2" 2>/dev/null && LEFT=1
    return 0
}
clean "Claude Code" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
[ -n "$CLAUDE_CONFIG_DIR" ] && clean "Claude Code" "$HOME/.claude/settings.json"
clean "Codex" "$HOME/.codex/hooks.json"
clean "Gemini CLI" "$HOME/.gemini/settings.json"

# The app, under either name it's had.
if pgrep -x NotchSoGood >/dev/null 2>&1; then
    killall NotchSoGood 2>/dev/null || true
    say "Quit the app"
fi
for APP in "$APPS/Notch So Good.app" "$APPS/NotchSoGood.app"; do
    [ -d "$APP" ] && rm -rf "$APP" && say "Removed $APP"
done

# The login item installs before 4.7 added.
PLIST="$HOME/Library/LaunchAgents/com.notchsogood.app.plist"
if [ -f "$PLIST" ]; then
    launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
    rm -f "$PLIST"
    say "Removed the old login item"
fi

# The bridge, once nothing calls it any more.
if [ -z "$LEFT" ]; then
    rm -f "$HOME/.notchsogood/hook.py"
    rm -rf "$HOME/.notchsogood/__pycache__"
    # Only if it's empty: anything else in there isn't ours to delete.
    rmdir "$HOME/.notchsogood" 2>/dev/null || true
    say "Removed the hook bridge"
else
    warn "Left ~/.notchsogood in place, because a hook still points at it."
fi

defaults delete com.notchsogood.app >/dev/null 2>&1 && say "Removed its settings"
rm -f "$SOCKETS/notchsogood.sock" "$SOCKETS/notchsogood-$(id -u).sock"

echo ""
echo -e "  ${DIM}Installed with Homebrew? Also run: brew uninstall --cask notch-so-good${RESET}"
echo ""
