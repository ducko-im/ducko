#!/bin/bash
# Press Up Arrow in the active chat tab's empty composer, which opens the newest message for editing in its bubble when
# that message is the user's own, and print the text in its editor. Raises the chat window first, since
# the keystroke goes to whatever window is key. Fails when the composer holds a draft, or when the newest message is
# someone else's or cannot be edited.
# Usage: ducko-edit-last.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

RESULT=$(osascript - << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            $(ducko_as_find_element_by_id '"message-field"' 'chatWin' 'message-field not found in the chat window' 'messageField')
            set draft to value of messageField
            if draft is not missing value and draft is not "" then return "ERROR: the composer holds a draft"
$(ducko_as_focus_element messageField)
            key code 126

$(ducko_as_await_element '"message-edit-field"' 'chatWin' 'window' 3 'Up Arrow started no edit' 'editField' '"chat"')
            return "EDITING:" & (value of editField)
        end tell
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    EDITING:*) echo "Editing: ${RESULT#EDITING:}" ;;
    *)         echo "$RESULT" >&2; exit 1 ;;
esac
