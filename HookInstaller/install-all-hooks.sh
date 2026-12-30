#!/bin/bash
# Connects every agent on this Mac to Notch So Good. One failing doesn't stop
# the others.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
status=0
found() { command -v "$1" >/dev/null 2>&1 || [ -d "$2" ]; }

if found claude "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; then bash "$DIR/install-hooks.sh" || status=$?
else echo "Claude Code: not on this Mac"; fi
bash "$DIR/install-codex-hooks.sh" || status=$?
bash "$DIR/install-gemini-hooks.sh" || status=$?

[ "$status" -eq 0 ] && echo "Done. Open Notch So Good, then start a session."
exit "$status"
