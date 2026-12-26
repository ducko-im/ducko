#!/bin/bash
# Point at a message in the active chat window and click a button of the bar that shows beside it, through
# ducko-hover-action.swift. The posted events move the pointer. What the button opens stays open.
# Usage: ducko-hover-action.sh react|reply|more [TEXT]
#   react:      opens the reaction picker
#   reply:      opens the reply compose bar
#   more:       opens the "…" menu, and prints its items
#   No TEXT:    points at the last message
#   TEXT:       points at the first message containing TEXT
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

usage() {
    echo "Usage: ducko-hover-action.sh react|reply|more [TEXT]" >&2
    exit 1
}

[[ $# -ge 1 && $# -le 2 ]] || usage
case "$1" in
    react | reply | more) ;;
    *) usage ;;
esac

APP_PID=$(ducko_app_pid)

RESULT=$(osascript << APPLESCRIPT
$(ducko_as_handlers)
on run
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)
if [[ "$RESULT" != ok ]]; then
    echo "$RESULT" >&2
    exit 1
fi

exec swift "$SCRIPT_DIR/ducko-hover-action.swift" "$APP_PID" "$1" "${2:-}"
