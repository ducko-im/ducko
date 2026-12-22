#!/bin/bash
# Drag a tab in the chat window's tab bar with the mouse, through ducko-drag-tab.swift, and print the new order.
# The posted events move the pointer.
# Usage: ducko-drag-tab.sh JID before|after TARGET_JID
#        ducko-drag-tab.sh JID hold-start|hold-end [SECONDS]
#   before, after:        drop the tab for JID directly before or after the tab for TARGET_JID. Fails when either tab is
#                         not fully in view, or when the tab is there already
#   hold-start, hold-end: hold the tab at that edge of the bar, which scrolls the bar while it hides tabs there, until
#                         the tab is the first or last one, for at most 30 seconds, or for SECONDS, then release it.
#                         Fails when the tab does not get there in the 30 seconds, is not fully in view, or is the first
#                         or last one already
# JIDs are tab identities as ducko-chat-tabs.sh list prints them. One without the account picks the first tab for that JID.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

usage() {
    echo "Usage: ducko-drag-tab.sh JID before|after TARGET_JID" >&2
    echo "       ducko-drag-tab.sh JID hold-start|hold-end [SECONDS]" >&2
    exit 1
}

case "${2:-}" in
    before | after)
        [[ $# -eq 3 && -n "$3" ]] || usage
        ;;
    hold-start | hold-end)
        [[ $# -eq 2 || ($# -eq 3 && "$3" =~ ^[0-9]+([.][0-9]+)?$) ]] || usage
        ;;
    *) usage ;;
esac
[[ -n "$1" ]] || usage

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

ORDER=$(swift "$SCRIPT_DIR/ducko-drag-tab.swift" "$APP_PID" "$@")
echo "Tab released, tabs now in this order:"
printf '%s\n' "$ORDER"
