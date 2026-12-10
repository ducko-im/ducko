#!/bin/bash
# Change MUC nickname via the participant sidebar context menu.
# Right-clicks participant rows to find the one exposing "Change Nickname…"
# (your own row), then fills the new nickname in the Change Nickname sheet. Succeeds once your
# row in the participant sidebar carries the new nickname, and fails with the sheet's error when
# it shows one, such as the room's refusal.
# Usage: ducko-change-nickname.sh NICKNAME
#   NICKNAME: precomposed (NFC), as the app stores it. Rows are matched code point by code point, so a decomposed
#             nickname finds no row and the script fails.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

NICKNAME="${1:?Usage: ducko-change-nickname.sh NICKNAME}"

RESULT=$(osascript - "$NICKNAME" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set newNick to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            -- The context menu and the Escape that dismisses a wrong one act on the key window.
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")

            -- Reveal the participant sidebar if it is not already shown.
            set sidebarElem to my findByAttr(chatWin, "AXIdentifier", "participant-sidebar", 0, 30)
            if sidebarElem is missing value then
                set toggleBtn to my findByAttr(chatWin, "AXIdentifier", "toggle-participant-sidebar", 0, 30)
                if toggleBtn is not missing value then
                    click toggleBtn
                    delay 0.5
                    set sidebarElem to my findByAttr(chatWin, "AXIdentifier", "participant-sidebar", 0, 30)
                end if
            end if
            if sidebarElem is missing value then return "ERROR: participant sidebar not found"

            -- "Change Nickname…" only appears on your own row, so probe each row
            -- context menu until it shows up, dismissing the others.
            set foundMenu to false
            repeat with r in (my collectByRole(sidebarElem, "AXGroup", 0, 30))
                perform action "AXShowMenu" of r
                delay 0.4
                set menuItem to missing value
                repeat with m in menus
                    set menuItem to my findByAttr(m, "AXIdentifier", "change-nickname-menu-item", 0, 8)
                    if menuItem is not missing value then exit repeat
                end repeat
                if menuItem is missing value then set menuItem to my findByAttr(chatWin, "AXIdentifier", "change-nickname-menu-item", 0, 30)
                if menuItem is not missing value then
                    set selfRowId to missing value
                    try
                        set selfRowId to value of attribute "AXIdentifier" of r
                    end try
                    click menuItem
                    set foundMenu to true
                    exit repeat
                end if
                key code 53
                delay 0.2
            end repeat
            if not foundMenu then return "ERROR: Change Nickname menu item not found (are you in this room?)"
            set newRowId to "participant-row-" & newNick
            -- Room nicknames are case-sensitive, so only the same nickname, compared exactly, is no change.
            if my isExactly(selfRowId, newRowId) then return "ERROR: the nickname is already " & newNick

            -- The Change Nickname sheet is a sheet of the chat window.
            $(ducko_as_await_element '"change-nickname-field"' chatWin sheets 5 'change-nickname-field not found' nickField '"chat"')
            $(ducko_as_fill_element "nickField" "newNick")
            -- Change has .defaultAction keyboard shortcut. The sheet stays open for up to 5 seconds while the room
            -- answers, and keeps a refusal in view.
            keystroke return
            $(ducko_as_await_sheet_closed chatWin chat '"change-nickname-field"' '"change-nickname-error"' 10 "the Change Nickname sheet stayed open")

            -- The sheet also closes when the room did not answer in time, so wait for your row to take the new
            -- nickname, and for your old row to be gone.
            set deadline to (current date) + 10
            repeat until (current date) > deadline
                delay 0.5
                if (my findByAttr(sidebarElem, "AXIdentifier", newRowId, 0, 30)) is not missing value then
                    if selfRowId is missing value or (my findByAttr(sidebarElem, "AXIdentifier", selfRowId, 0, 30)) is missing value then return "ok"
                end if
            end repeat
            return "ERROR: your row in the sidebar did not change to " & newNick
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Nickname changed to $NICKNAME"
