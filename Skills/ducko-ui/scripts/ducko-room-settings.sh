#!/bin/bash
# Open a room's Room Settings window via its context menu, or bring forward the one already open, without the menu.
# Succeeds once the window has loaded the room.
# A window this script opens fails with its load error, such as a configuration the server would not send.
# An open window is brought forward whatever error it shows, since that error comes from an earlier action. So a script
# can still Save again or Cancel after a failed Save.
# Skipping the menu also lets the script work while Contacts is closed, as after a join that created the room.
# A room listed for more than one account stops before the menu, since the row the menu opens on would then be a guess.
# Usage: ducko-room-settings.sh <ROOM_JID>
#   ROOM_JID: The JID of the room (its row must be visible in the Rooms section unless its Room Settings window is open)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

if [[ $# -lt 1 ]]; then
    echo "Usage: ducko-room-settings.sh <ROOM_JID>" >&2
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
            set openPrefix to "room-settings-window-" & roomJID & "|"
$(ducko_as_find_content_window openPrefix '""' openWin openWinId)
            set wasOpen to (openWin is not missing value)
            if not wasOpen then
            $(ducko_as_raise_scene_window "contacts" "Contacts window not found" "contactWin")
            -- A room listed for several accounts has a row with this identifier for each, so the menu would open on a guess.
            if my countOf(targetId, my collectIdentifiers(contactWin, targetId, 0, 30)) > 1 then return "ERROR: " & roomJID & " is listed for more than one account"
            $(ducko_as_find_element_by_id 'targetId' 'contactWin' 'room row not found for " & roomJID & "' 'targetRow')
            $(ducko_as_click_context_menu_item "Room Settings…" 'targetRow' 'contactWin' "Room Settings menu item not found (are you an owner?)" continue)
            end if
$(ducko_as_raise_room_settings roomJID "the Room Settings window did not open")
            if wasOpen then return "ok"
            set settingsError to my findByAttr(settingsWin, "AXIdentifier", "room-settings-error", 0, 30)
            if settingsError is not missing value then return "ERROR: " & (value of settingsError)
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Room Settings window opened for $ROOM_JID"
