#!/bin/bash
# Remove a listed room via its context menu's "Remove from List…", then choose in the dialog whether to keep its
# history. The room is left, stops rejoining on connect, and its bookmark stops auto-joining. Stops before confirming
# when the room is listed for more than one account, since the row the menu opens on would then be a guess.
# Usage: ducko-remove-room.sh <ROOM_JID> keep|delete
#   ROOM_JID: The JID of the room (must be visible in the Rooms section)
#   keep|delete: Keep History or Delete History
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

if [[ $# -lt 2 || ( "$2" != keep && "$2" != delete ) ]]; then
    echo "Usage: ducko-remove-room.sh <ROOM_JID> keep|delete" >&2
    exit 1
fi

ROOM_JID="$1"
CHOICE_LABEL="Keep History"
[[ "$2" == delete ]] && CHOICE_LABEL="Delete History"
ducko_require_single_app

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
            -- A leftover confirmation would otherwise be the one the confirm step presses.
            if (count of sheets of contactWin) > 0 then return "ERROR: a dialog is already open in the Contacts window"
            if my countOf(targetId, my collectIdentifiers(contactWin, targetId, 0, 30)) > 1 then return "ERROR: " & roomJID & " is listed for more than one account"
            $(ducko_as_find_element_by_id 'targetId' 'contactWin' 'room row not found for " & roomJID & "' 'targetRow')
            $(ducko_as_click_context_menu_item "Remove from List…" 'targetRow' 'contactWin' 'Remove from List… menu item not found: the room is being joined, its account is offline, or its bookmarks are still loading')
        end tell
    end tell
end run
APPLESCRIPT
)

if [[ "$RESULT" != "ok" ]]; then
    echo "$RESULT" >&2
    exit 1
fi

CONFIRM_RESULT=$(osascript - << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    tell application "System Events"
        tell process "DuckoUITest"
            $(ducko_as_find_scene_window "contacts" "contactWin")
            if contactWin is missing value then return "ERROR: Contacts window not found"
            $(ducko_as_click_button_by_label "$CHOICE_LABEL" 'contactWin' "$CHOICE_LABEL button not found")
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$CONFIRM_RESULT" "Removed room $ROOM_JID ($CHOICE_LABEL)"
