#!/bin/bash
# Close the edit of a sent message in the active chat tab, with Esc in its bubble or with the bubble's Cancel button.
# The message keeps the text it was sent with. Succeeds once the edit has closed.
# Usage: ducko-edit-cancel.sh [escape|button]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

HOW="${1:-escape}"
case "$HOW" in
    escape|button) ;;
    *) echo "Usage: ducko-edit-cancel.sh [escape|button]" >&2; exit 1 ;;
esac

RESULT=$(osascript - "$HOW" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set cancelWith to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            $(ducko_as_find_element_by_id '"message-edit-field"' 'chatWin' 'no message is being edited' 'editField')
            if cancelWith is "button" then
                $(ducko_as_click_element_by_id '"message-edit-cancel"' 'chatWin' 'the Cancel button was not found')
            else
$(ducko_as_focus_element editField)
                key code 53
            end if

            set deadline to (current date) + 5
            repeat until (current date) > deadline
                delay 0.3
                -- Looked up on each pass, since the title of the window can change meanwhile.
$(ducko_as_find_scene_window "chat" "chatWin")
                if chatWin is missing value then return "ERROR: the chat window is gone"
                if (my findByAttr(chatWin, "AXIdentifier", "message-edit-field", 0, 30)) is missing value then return "ok"
            end repeat
            return "ERROR: the edit did not close"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Edit closed"
