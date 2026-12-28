#!/bin/bash
# Press Join… in the active room tab's membership banner, which shows it for a destroyed room whose owner named a
# replacement. It opens the Join Room form as a sheet, fixed to the replacement and the account. Fails when no sheet
# opens. Prints the room and nickname the sheet filled in, whether the room field is fixed, and whether the sheet lists
# rooms, which only the Join Room window does.
# Usage: ducko-room-banner-join.sh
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
            $(ducko_as_find_element_by_id '"room-join-replacement-button"' 'chatWin' "room-join-replacement-button not found: the room is not destroyed, its owner named no replacement, or the account is offline" 'joinButton')
            if not (enabled of joinButton) then return "ERROR: room-join-replacement-button is disabled (the account's bookmarks are still loading)"
            click joinButton
$(ducko_as_return_join_sheet chatWin 'ERROR: no Join Room sheet opened')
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
