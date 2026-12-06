#!/bin/bash
# Press Up Arrow in the active chat tab's empty composer and print the text it puts there. Up Arrow starts editing the
# newest message when that is the user's own. Raises the chat window first, since the keystroke goes to whatever window
# is key. Fails when the composer holds a draft, or when the newest message is someone else's or cannot be edited.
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

            -- The field is looked up again on each pass, because the element found before the edit bar appeared
            -- keeps reading the empty draft.
            set deadline to (current date) + 3
            repeat until (current date) > deadline
                delay 0.3
$(ducko_as_find_scene_window "chat" "chatWin")
                if chatWin is not missing value then
                    set messageField to my findByAttr(chatWin, "AXIdentifier", "message-field", 0, 30)
                    if messageField is not missing value then
                        set draft to value of messageField
                        if draft is not missing value and draft is not "" then return "EDITING:" & draft
                    end if
                end if
            end repeat
            return "ERROR: Up Arrow started no edit"
        end tell
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    EDITING:*) echo "Editing: ${RESULT#EDITING:}" ;;
    *)         echo "$RESULT" >&2; exit 1 ;;
esac
