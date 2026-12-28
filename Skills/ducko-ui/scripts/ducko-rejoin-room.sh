#!/bin/bash
# Join a listed room you are not in via its context menu's "Join", which offers itself in place of "Leave Room" while
# the account is connected, the room is not being joined and was not destroyed, and the account's bookmarks have loaded.
# Usage: ducko-rejoin-room.sh <ROOM_JID>
#   ROOM_JID: The JID of the room (must be visible in the Rooms section)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

if [[ $# -lt 1 ]]; then
    echo "Usage: ducko-rejoin-room.sh <ROOM_JID>" >&2
    exit 1
fi

ROOM_JID="$1"

RESULT=$(osascript - "$ROOM_JID" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set roomJID to item 1 of argv
    set targetId to "room-row-" & roomJID
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "contacts" "Contacts window not found" "contactWin")
            $(ducko_as_find_element_by_id 'targetId' 'contactWin' 'room row not found for " & roomJID & "' 'targetRow')
            $(ducko_as_click_context_menu_item "Join" 'targetRow' 'contactWin' 'Join menu item not found: the room is joined or being joined, it was destroyed, its account is offline, or its bookmarks are still loading')
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Joining room $ROOM_JID"
