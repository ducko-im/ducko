#!/bin/bash
# Destroy a room from its Room Settings window: opens the window, presses Destroy Room…, then chooses in the dialog
# whether to keep the room's history. Succeeds once the window has closed, and fails with the window's error, such as
# the server's refusal, which leaves the window open. What fails after the room is destroyed shows in the Contacts
# notice, which this script does not read.
# Usage: ducko-destroy-room.sh ROOM_JID keep|delete
#   ROOM_JID: The JID of the room to destroy (its row must be visible in the Rooms section unless its Room Settings
#             window is open)
#   keep|delete: Destroy Room Only or Destroy Room and Delete Chat History
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

if [[ $# -lt 2 || ( "$2" != keep && "$2" != delete ) ]]; then
    echo "Usage: ducko-destroy-room.sh ROOM_JID keep|delete" >&2
    exit 1
fi

ROOM_JID="$1"
CHOICE_LABEL="Destroy Room Only"
[[ "$2" == delete ]] && CHOICE_LABEL="Destroy Room and Delete Chat History"

ducko_require_single_app
"$SCRIPT_DIR/ducko-room-settings.sh" "$ROOM_JID" > /dev/null

RESULT=$(osascript - "$ROOM_JID" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set roomJID to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
$(ducko_as_raise_room_settings roomJID 'no Room Settings window is open for " & roomJID & "')
            if (count of sheets of settingsWin) > 0 then return "ERROR: the Room Settings window already shows a dialog"
            $(ducko_as_click_element_by_id '"room-settings-destroy"' settingsWin 'Destroy Room button not found')
$(ducko_as_confirm_in_dialog settingsWin "$CHOICE_LABEL" "Destroy Room")
$(ducko_as_await_window_closed settingsPrefix '"room-settings-error"' 15 "the Room Settings window stayed open" content settingsAccount)
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Destroyed room $ROOM_JID ($CHOICE_LABEL)"
