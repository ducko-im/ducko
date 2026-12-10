#!/bin/bash
# Replace the text of the message being edited in the active chat tab and save it, with Return or with the bubble's
# Save button. Start the edit first, with ducko-edit-last.sh or the message's Edit menu item. Succeeds once the edit has
# closed and the edited message's bubble shows the text. A failed save keeps the edit open and prints the reason shown
# under it.
# Usage: ducko-edit-save.sh TEXT [return|button]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

TEXT="${1:?Usage: ducko-edit-save.sh TEXT [return|button]}"
HOW="${2:-return}"
case "$HOW" in
    return|button) ;;
    *) echo "Usage: ducko-edit-save.sh TEXT [return|button]" >&2; exit 1 ;;
esac

# A correction is sent trimmed, so the bubble shows the text without its outer whitespace.
SAVED=$(ducko_trim "$TEXT")

RESULT=$(osascript - "$TEXT" "$HOW" "$SAVED" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set newText to item 1 of argv
    set saveWith to item 2 of argv
    set savedText to item 3 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            $(ducko_as_find_element_by_id '"message-edit-field"' 'chatWin' 'no message is being edited' 'editField')
            -- The bubble being edited, so the saved text is looked for in it rather than anywhere in the chat.
            set bubbleID to missing value
            set walker to editField
            repeat 30 times
                try
                    set walker to value of attribute "AXParent" of walker
                on error
                    exit repeat
                end try
                try
                    set walkerID to (value of attribute "AXIdentifier" of walker) as text
                    if walkerID starts with "message-bubble-" then
                        set bubbleID to walkerID
                        exit repeat
                    end if
                end try
            end repeat
            if bubbleID is missing value then return "ERROR: the bubble of the edited message was not found"
            $(ducko_as_fill_element "editField" "newText")
            -- macOS text substitution can change typed text, such as a double space into a period, which the bubble
            -- check below could still pass. Compared by character ids: text comparison takes some different
            -- characters as equal, such as a fullwidth digit and its ASCII form.
            set typedText to ""
            try
                set typedText to (value of editField) as text
            end try
            if (id of typedText) is not (id of newText) then return "ERROR: the edit field reads \"" & typedText & "\", not the text typed"
            if saveWith is "button" then
                $(ducko_as_click_element_by_id '"message-edit-save"' 'chatWin' 'the Save button was not found')
            else
                keystroke return
            end if

            set editClosed to false
            set deadline to (current date) + 10
            repeat until (current date) > deadline
                delay 0.5
                -- Looked up on each pass, since the title of the window can change meanwhile.
$(ducko_as_find_scene_window "chat" "chatWin")
                if chatWin is missing value then return "ERROR: the chat window is gone"
                set failure to my findByAttr(chatWin, "AXIdentifier", "message-edit-error", 0, 30)
                if failure is not missing value then
                    set failureText to "the bubble shows an error"
                    try
                        set failureText to (value of failure) as text
                    end try
                    return "ERROR: the save failed: " & failureText
                end if
                set editClosed to (my findByAttr(chatWin, "AXIdentifier", "message-edit-field", 0, 30)) is missing value
                if editClosed then
                    set bubble to my findByAttr(chatWin, "AXIdentifier", bubbleID, 0, 30)
                    if bubble is not missing value then
                        -- A bubble of plain text is one text element; one with a quote or links holds its texts inside.
                        set bubbleText to ""
                        try
                            set bubbleText to (value of bubble) as text
                        end try
                        if bubbleText contains savedText then return "ok"
                        if (count of my messageTextsContaining(bubble, savedText)) > 0 then return "ok"
                    end if
                end if
            end repeat
            if editClosed then return "ERROR: the edited bubble does not show the saved text"
            return "ERROR: the edit did not close"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Saved: $SAVED"
