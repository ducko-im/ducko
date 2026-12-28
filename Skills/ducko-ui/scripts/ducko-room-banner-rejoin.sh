#!/bin/bash
# Press Rejoin in the active room tab's membership banner, which shows while the account is connected and you are not
# in the room. "Rejoin" joins under the stored nickname. "Rejoin…", offered after the room refused the nickname or
# asked for a password, opens the Join Room form as a sheet, fixed to the room and account. Prints whether the sheet
# opened, the room and nickname it filled in, whether the room field is fixed, and whether the sheet lists rooms, which
# only the Join Room window does.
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
            $(ducko_as_find_element_by_id '"room-rejoin-button"' 'chatWin' "room-rejoin-button not found: you are in the room, it was destroyed, or only a room admin can let you back in" 'rejoinButton')
            if not (enabled of rejoinButton) then return "ERROR: room-rejoin-button is disabled (the account's bookmarks are still loading)"
            click rejoinButton
$(ducko_as_return_join_sheet chatWin 'no Join Room sheet opened')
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
