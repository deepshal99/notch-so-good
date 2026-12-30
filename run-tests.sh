#!/bin/bash
# Runs every automated check in the project, a few at a time.
#   bash run-tests.sh            everything
#   bash run-tests.sh --no-app   without the app itself (it needs a screen)
set -uo pipefail
cd "$(dirname "$0")"

BOLD='\033[1m'; GREEN='\033[0;32m'; RED='\033[0;31m'; DIM='\033[2m'; RESET='\033[0m'
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
names=(); jobs_at_once=4

# A check: its output is kept and shown in order, its result in <name>.status.
start() {
    local name="$1"; shift
    names+=("$name")
    while [ "$(jobs -rp | wc -l)" -ge "$jobs_at_once" ]; do sleep 0.1; done
    ( "$@" > "$OUT/$name.log" 2>&1; echo $? > "$OUT/$name.status" ) &
}

# A Swift test: compiled with just the files it needs, then run.
swift_test() {
    local name="$1"; shift
    swiftc -O -suppress-warnings "$@" "Tests/$name/main.swift" -o "$OUT/$name.bin" && "$OUT/$name.bin"
}

release_build() {
    local log; log=$(swift build -c release 2>&1) || { grep -E "error:" <<< "$log" || tail -20 <<< "$log"; return 1; }
    if grep -E "error:|warning:" <<< "$log"; then return 1; fi
    echo "  builds clean"
}

shell_syntax() { for f in *.sh HookInstaller/*.sh; do bash -n "$f" || return 1; done; echo "  all scripts parse"; }

U=NotchSoGood/Utilities; M=NotchSoGood/Models; S=NotchSoGood/Services; C=NotchSoGood/Character
NOTE="$M/NotchNotification.swift $M/NotificationType.swift $M/AgentRequest.swift $M/RequestCaution.swift $U/ColorHex.swift $U/PlainText.swift $U/RequestTitle.swift $U/CommandRisk.swift"

start "Release build" release_build
start "Elapsed time" swift_test ElapsedFormatterTests $U/ElapsedFormatter.swift
start "Focus targeting" swift_test FocusTargetingTests $U/ProcessTree.swift $U/WindowMatcher.swift
start "Usage limits" swift_test UsageLimitsTests $S/UsageLimitsParser.swift
start "Displays" swift_test DisplayTests $U/DisplayRouter.swift $U/NotchGeometry.swift $U/ProcessTree.swift $NOTE
start "Command risk" swift_test CommandRiskTests $U/CommandRisk.swift
start "Requests" swift_test RequestTests $U/RequestTitle.swift $U/ProjectFile.swift
start "Character" swift_test CharacterEngineTests $C/CharacterModel.swift $C/CharacterEngine.swift $C/CharacterStateMapping.swift $M/StopFailure.swift $NOTE
start "Usage forecast" swift_test UsageForecastTests $U/UsageForecast.swift
start "Task titles" swift_test TaskTitleTests $U/TaskTitle.swift
start "Plain text" swift_test PlainTextTests $U/PlainText.swift
start "Scripts" shell_syntax
start "Hook bridge" python3 HookInstaller/test_hook.py
start "Hook installers" python3 HookInstaller/test_agent_hooks.py
wait

if [ "${1:-}" != "--no-app" ]; then
    # The real app with the real hooks, on a private socket and with see-through
    # windows: an installed copy keeps running.
    if swift build > "$OUT/debug.log" 2>&1; then
        for group in Approvals "Titles PlansAndQuestions Settings" "Finishing RunningOut Spaces"; do
            start "App ($(tr ' ' ',' <<< "$group"))" python3 HookInstaller/test_app.py $group
        done
        wait
    else
        names+=("App"); cp "$OUT/debug.log" "$OUT/App.log"; echo 1 > "$OUT/App.status"
    fi
fi

fail=0
for name in "${names[@]}"; do
    if [ "$(cat "$OUT/$name.status" 2>/dev/null)" = 0 ]; then
        echo -e "${GREEN}✓${RESET} ${BOLD}$name${RESET} ${DIM}$(grep -v '^$' "$OUT/$name.log" | grep -v '^OK$' | tail -1 | sed 's/^ *//')${RESET}"
    else
        fail=1
        echo -e "${RED}✗ ${BOLD}$name${RESET}"; tail -60 "$OUT/$name.log" | sed 's/^/    /'
    fi
done
echo ""
[ "$fail" -eq 0 ] && echo -e "${GREEN}${BOLD}All checks passed.${RESET}" || { echo -e "${RED}${BOLD}Some checks failed.${RESET}"; exit 1; }
