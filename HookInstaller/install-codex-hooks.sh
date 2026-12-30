#!/bin/bash
# Connects OpenAI Codex CLI to Notch So Good.
#   bash install-codex-hooks.sh            # connect (again)
#   bash install-codex-hooks.sh --remove   # disconnect
# The work is in agent_hooks.py. Exits 3 when python3 can't run on this Mac.
set -e
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/python.sh"
ACTION=install
[ "$1" = "--remove" ] && ACTION=remove
# -B: never write bytecode into the app bundle, which would break its signature.
exec "$PYTHON" -B "$DIR/agent_hooks.py" "$ACTION" codex
