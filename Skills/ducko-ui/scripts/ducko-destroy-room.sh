#!/bin/bash
# Destroy a room from its Room Settings window: opens the window, presses Destroy Room… and confirms Destroy in its
# dialog. Succeeds once the window has closed, and fails with the window's error, such as the server's refusal, which
# leaves the window open.
# Usage: ducko-destroy-room.sh ROOM_JID
#   ROOM_JID: The JID of the room to destroy (its row must be visible in the Rooms section unless its Room Settings
#             window is open)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

if [[ $# -lt 1 ]]; then
    echo "Usage: ducko-destroy-room.sh ROOM_JID" >&2
    exit 1
fi

ROOM_JID="$1"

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
$(ducko_as_confirm_in_dialog settingsWin "Destroy" "Destroy Room")
$(ducko_as_await_window_closed settingsPrefix '"room-settings-error"' 15 "the Room Settings window stayed open" content settingsAccount)
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Destroyed room $ROOM_JID"
