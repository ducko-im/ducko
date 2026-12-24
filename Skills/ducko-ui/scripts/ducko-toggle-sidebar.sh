#!/bin/bash
# Raise the chat window and toggle the participant sidebar of the room in its selected tab.
# Only works for groupchat (MUC) conversations. Uses accessibility identifiers.
# Usage: ducko-toggle-sidebar.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

RESULT=$(osascript << APPLESCRIPT
$(ducko_as_handlers)
on run
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            $(ducko_as_click_element_by_id '"toggle-participant-sidebar"' 'chatWin' "toggle-participant-sidebar not found (is this a groupchat window?)")
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

if [[ "$RESULT" == ok ]]; then
    echo "Participant sidebar toggled"
else
    echo "$RESULT" >&2
    exit 1
fi
