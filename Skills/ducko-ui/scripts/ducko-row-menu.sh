#!/bin/bash
# Open a contact or room row's context menu and pick Pin, Unpin, Mute, Unmute, Move Up or Move Down. A contact shown in
# two groups is the same contact on the same account, so its first row is used. A room listed for more than one account
# stops without opening a menu, since the row the menu opens on would then be a guess.
# Usage: ducko-row-menu.sh contact|room <ID> pin|unpin|mute|unmute|move-up|move-down
#   ID: The row's JID, or {jid}|{account-jid} for a contact on more than one account
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

usage() {
    echo "Usage: ducko-row-menu.sh contact|room <ID> pin|unpin|mute|unmute|move-up|move-down" >&2
    exit 1
}

[[ $# -eq 3 ]] || usage
case "$1" in
    contact|room) KIND="$1" ;;
    *) usage ;;
esac
ROW_ID="$2"
case "$3" in
    pin) ITEM="Pin" ;;
    unpin) ITEM="Unpin" ;;
    mute) ITEM="Mute" ;;
    unmute) ITEM="Unmute" ;;
    move-up) ITEM="Move Up" ;;
    move-down) ITEM="Move Down" ;;
    *) usage ;;
esac
ducko_require_single_app

RESULT=$(osascript - "$KIND" "$ROW_ID" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set rowKind to item 1 of argv
    set rowID to item 2 of argv
    set targetId to rowKind & "-row-" & rowID
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "contacts" "Contacts window not found" "contactWin")
            if rowKind is "room" and my countOf(targetId, my collectIdentifiers(contactWin, targetId, 0, 30)) > 1 then return "ERROR: " & rowID & " is listed for more than one account"
            $(ducko_as_find_element_by_id 'targetId' 'contactWin' '" & rowKind & " row not found for " & rowID & "' 'targetRow')
            $(ducko_as_click_context_menu_item "$ITEM" 'targetRow' 'contactWin' "$ITEM menu item not found: the row already reads otherwise, or has no neighbor that way" return direct)
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Picked $ITEM on $KIND row $ROW_ID"
