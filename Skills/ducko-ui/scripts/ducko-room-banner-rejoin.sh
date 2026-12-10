#!/bin/bash
# Press Rejoin in the active room tab's membership banner, which shows while the account is connected and you are not
# in the room. "Rejoin" joins under the stored nickname. "Rejoin…", offered after the room refused the nickname or
# asked for a password, opens the Join Room form as a sheet, fixed to the room and account. Prints whether the sheet
# opened, the nickname it filled in, whether the room field is fixed, and whether the sheet lists rooms, which only the
# Join Room window does.
# Usage: ducko-room-banner-rejoin.sh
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
            $(ducko_as_find_element_by_id '"room-rejoin-button"' 'chatWin' "room-rejoin-button not found: you are in the room, or only a room admin can let you back in" 'rejoinButton')
            if not (enabled of rejoinButton) then return "ERROR: room-rejoin-button is disabled (the account's bookmarks are still loading)"
            click rejoinButton
            set sheetDeadline to (current date) + 3
            repeat
                set nicknameField to my findInSheets(chatWin, "room-nickname-field")
                if nicknameField is not missing value then exit repeat
                if (current date) > sheetDeadline then return "no Join Room sheet opened"
                delay 0.3
            end repeat
            set roomField to my findInSheets(chatWin, "room-jid-field")
            set roomFixed to "no"
            if roomField is not missing value then
                if not (enabled of roomField) then set roomFixed to "yes"
            end if
            set roomList to "no"
            if (my findInSheets(chatWin, "room-directory-list")) is not missing value then set roomList to "yes"
            return "Join Room sheet open, nickname: " & (value of nicknameField as text) & ", room fixed: " & roomFixed & ", room list: " & roomList
        end tell
    end tell
end run
APPLESCRIPT
)

if [[ "$RESULT" == ERROR:* ]]; then
    echo "$RESULT" >&2
    exit 1
fi
echo "$RESULT"
