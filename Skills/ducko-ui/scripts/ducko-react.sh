#!/bin/bash
# Right-click a message in the active chat window, select React… and pick an emoji, which adds the user's reaction or
# removes the one they have there. Succeeds once the message shows the change, for which it opens the list behind "+N"
# when the emoji is not among the chips shown.
# In an encrypted chat where nobody has a trusted device, the reaction waits for the user's decisions about devices, which
# ducko-device-approval.sh makes, and the script fails.
# Usage: ducko-react.sh EMOJI [TEXT]
#   EMOJI:      one of the emoji the picker offers, spelled as it draws in color (❤️ rather than ❤)
#   No TEXT:    reacts to the last message
#   TEXT:       reacts to the first message containing TEXT
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

if [[ $# -lt 1 || $# -gt 2 || -z "$1" ]]; then
    echo "Usage: ducko-react.sh EMOJI [TEXT]" >&2
    exit 1
fi
EMOJI="$1"
TEXT="${2:-}"

RESULT=$(osascript - "$EMOJI" "$TEXT" << APPLESCRIPT
$(ducko_as_handlers)
-- Whether the user has the reaction el, a chip on a message or a button of the picker. AXSelected is absent otherwise.
on isMarkedOwn(el)
    tell application "System Events"
        try
            return (value of attribute "AXSelected" of el) is true
        end try
    end tell
    return false
end isMarkedOwn

on run argv
    set emoji to item 1 of argv
    set searchText to item 2 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "no chat window found" "chatWin")
            if (count of my collectIdentifiers(chatWin, "reaction-pick-", 0, 30)) > 0 then return "ERROR: a reaction picker is already open"

            $(ducko_as_find_message_by_text "searchText" "chatWin")
            if bubbleId is missing value then return "ERROR: no matching message found"

            $(ducko_as_click_context_menu_item "React…" 'targetElem' 'chatWin' "React… menu item not found (the message or the room takes no reactions)" 'continue')

            set pickerDeadline to (current date) + 5
            repeat
                set offeredIds to my collectIdentifiers(chatWin, "reaction-pick-", 0, 30)
                if (count of offeredIds) > 0 then exit repeat
                if (current date) > pickerDeadline then return "ERROR: the reaction picker did not open"
                delay 0.3
            end repeat
            set pickButton to my findByAttr(chatWin, "AXIdentifier", "reaction-pick-" & emoji, 0, 30)
            if pickButton is missing value then
                set offeredText to ""
                repeat with offeredId in offeredIds
                    set offeredText to offeredText & " " & my idSuffix("reaction-pick-", contents of offeredId)
                end repeat
                if frontmost then key code 53
                return "ERROR: the picker offers only" & offeredText
            end if
            set wasOwn to my isMarkedOwn(pickButton)
            click pickButton

            set changeDeadline to (current date) + 10
            set opensList to false
            set outcome to "ERROR: the message did not show the change"
            repeat
                delay 0.3
                set bubble to my findByAttr(chatWin, "AXIdentifier", bubbleId, 0, 30)
                if bubble is not missing value then
                    set chip to my findByAttr(bubble, "AXIdentifier", "message-reaction-" & emoji, 0, 30)
                    set isKnown to true
                    if chip is missing value then
                        set moreButton to my findByAttr(bubble, "AXIdentifier", "message-reactions-more", 0, 30)
                        if moreButton is not missing value then
                            -- The list of all reactions is in a popover, which is the only one open.
                            set allReactions to my findByAttr(chatWin, "AXRole", "AXPopover", 0, 30)
                            if allReactions is missing value then
                                set isKnown to false
                                if not opensList then
                                    set opensList to true
                                    click moreButton
                                    -- In a long chat, one look at its elements takes longer than the deadline allows.
                                    set changeDeadline to (current date) + 10
                                end if
                            else
                                set chip to my findByAttr(allReactions, "AXIdentifier", "message-reaction-" & emoji, 0, 30)
                                -- A list that shows no reaction at all has not been read, so it does not tell that this one is gone.
                                if chip is missing value then set isKnown to (count of my collectIdentifiers(allReactions, "message-reaction-", 0, 30)) > 0
                            end if
                        end if
                    end if
                    if isKnown then
                        set isOwn to false
                        if chip is not missing value then set isOwn to my isMarkedOwn(chip)
                        if isOwn is not wasOwn then
                            set outcome to "ADDED"
                            if wasOwn then set outcome to "REMOVED"
                            exit repeat
                        end if
                    end if
                end if
                if (current date) > changeDeadline then exit repeat
            end repeat
            if opensList and frontmost then key code 53
            if outcome starts with "ERROR" and (my findByAttr(chatWin, "AXIdentifier", "device-approval-bar", 0, 30)) is not missing value then return "ERROR: the reaction waits for decisions about devices, which ducko-device-approval.sh makes"
            return outcome
        end tell
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    ADDED)   echo "Added $EMOJI" ;;
    REMOVED) echo "Removed $EMOJI" ;;
    *)       echo "$RESULT" >&2; exit 1 ;;
esac
