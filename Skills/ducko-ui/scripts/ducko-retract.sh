#!/bin/bash
# Retract a message via its context menu in the active chat window.
# Usage: ducko-retract.sh [TEXT]
#   No args:   retracts the last outgoing message
#   TEXT:       retracts the first message containing TEXT
# Succeeds once the message shows as retracted. A retraction that fails prints what the chat shows since.
# In an encrypted chat where nobody has a trusted device, the retraction waits for the user's decisions about devices, which
# ducko-device-approval.sh makes, and the script fails.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

TEXT="${1:-}"

RESULT=$(osascript - "$TEXT" << APPLESCRIPT
$(ducko_as_handlers)
-- The texts beside the message list, such as an error above the message field. Without the messages, the walk stays short.
on textsBeside(messageList)
    set acc to {}
    tell application "System Events"
        try
            repeat with c in (UI elements of (value of attribute "AXParent" of messageList))
                set childId to missing value
                try
                    set childId to value of attribute "AXIdentifier" of c
                end try
                if not (my isExactly(childId, "message-list")) then
                    try
                        if (role of c) is "AXStaticText" then set end of acc to (value of c) as text
                    end try
                    set acc to acc & (my collectTextValues(c, 0, 30))
                end if
            end repeat
        end try
    end tell
    return acc
end textsBeside

on run argv
    set searchText to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "no chat window found" "chatWin")

            $(ducko_as_find_message_by_text "searchText" "chatWin")
            if bubbleId is missing value then return "ERROR: no matching message found"
            set priorTexts to my textsBeside(msgRoot)

            $(ducko_as_click_context_menu_item "Retract" 'targetElem' 'chatWin' "Retract menu item not found (not an outgoing message?)" 'continue')
            set deadline to (current date) + 15
            repeat
                delay 0.5
                -- Looked up on each pass, since the title of the window can change meanwhile.
$(ducko_as_find_scene_window "chat" "chatWin")
                if chatWin is missing value then return "ERROR: the chat window is gone"
                -- Found by its identifier, since its text is gone once it is retracted.
                set bubble to my findByAttr(chatWin, "AXIdentifier", bubbleId, 0, 30)
                if bubble is not missing value then
                    -- A bubble whose parts are combined reads the notice first. Any other holds the notice as its own element.
                    set bubbleText to ""
                    try
                        set bubbleText to (value of bubble) as text
                    end try
                    if bubbleText starts with "This message was retracted" then return "ok"
                    if (my findByAttr(bubble, "AXIdentifier", "retracted-message", 0, 30)) is not missing value then return "ok"
                end if
                if (my findByAttr(chatWin, "AXIdentifier", "device-approval-bar", 0, 30)) is not missing value then return "ERROR: the retraction waits for decisions about devices, which ducko-device-approval.sh makes"
                if (current date) > deadline then exit repeat
            end repeat
            set failure to "ERROR: the message does not show as retracted"
            set messageList to my findByAttr(chatWin, "AXIdentifier", "message-list", 0, 30)
            if messageList is not missing value then
                repeat with shownText in my textsBeside(messageList)
                    if my countOf(contents of shownText, priorTexts) is 0 then set failure to failure & ". The chat now shows: " & (contents of shownText)
                end repeat
            end if
            return failure
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Message retracted"
