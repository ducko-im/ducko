#!/bin/bash
# Pick a role for someone in the Members tab of a room's Room Settings window. Opens the window and its Members tab
# first, through ducko-room-settings-tab.sh. A JID without a row is added with Address and Add, which lists it as
# Member, before its role is picked. The role waits for Save: --save then saves the window and --cancel closes it
# without saving, both through ducko-room-config-save.sh. Without either, the window stays open with the change pending.
# Succeeds once the row's pop-up shows the role, or, for an address added since the window loaded, once Remove has
# dropped its row, and with --save or --cancel once the window has closed. Fails with the Members tab's error, such as
# an invalid address, or with the window's error after Save.
# Usage: ducko-set-affiliation.sh ROOM_JID JID <owner|admin|member|banned|remove|none> [--save|--cancel]
#   ROOM_JID:    The room JID (its row must be visible in the Rooms section unless its Room Settings window is open)
#   JID:         The bare JID, lowercase as the app lists it in affiliation-row-{jid}
#   remove|none: takes the role away, and drops an address added since the window loaded, whose row then goes; a JID
#                without a row fails
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-set-affiliation.sh ROOM_JID JID <owner|admin|member|banned|remove|none> [--save|--cancel]"
ROOM_JID="${1:-}"
AFF_JID="${2:-}"
case "${3:-}" in
    owner)       ROLE_TITLE="Owner" ;;
    admin)       ROLE_TITLE="Admin" ;;
    member)      ROLE_TITLE="Member" ;;
    banned)      ROLE_TITLE="Banned" ;;
    remove|none) ROLE_TITLE="Remove" ;;
    *)           echo "$USAGE" >&2; exit 1 ;;
esac
FINISH="${4:-}"
if [[ -z "$ROOM_JID" || -z "$AFF_JID" || $# -gt 4 ]] || [[ -n "$FINISH" && "$FINISH" != --save && "$FINISH" != --cancel ]]; then
    echo "$USAGE" >&2
    exit 1
fi

"$SCRIPT_DIR/ducko-room-settings-tab.sh" "$ROOM_JID" Members > /dev/null

# Remove on an address added since the window loaded drops its row, so the pop-up goes with it.
ROW_DROPPED='(roleTitle is "Remove" and (my findByAttr(settingsWin, "AXIdentifier", rowId, 0, 30)) is missing value)'

RESULT=$(osascript - "$ROOM_JID" "$AFF_JID" "$ROLE_TITLE" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set roomJID to item 1 of argv
    set affJID to item 2 of argv
    set roleTitle to item 3 of argv
    set rowId to "affiliation-row-" & affJID
    set roleId to "affiliation-role-" & affJID
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
$(ducko_as_raise_room_settings roomJID 'no Room Settings window is open for " & roomJID & "')
            -- A member list that failed to load shows its error in place of the list and the Address field.
            set affField to my findByAttr(settingsWin, "AXIdentifier", "affiliation-jid-field", 0, 30)
            if affField is missing value then
                set membersError to my findByAttr(settingsWin, "AXIdentifier", "affiliation-error", 0, 30)
                if membersError is not missing value then return "ERROR: " & (value of membersError)
                return "ERROR: the Members tab shows no Address field"
            end if
            if (my findByAttr(settingsWin, "AXIdentifier", rowId, 0, 30)) is missing value then
                if roleTitle is "Remove" then return "ERROR: " & affJID & " has no role in the room"
                $(ducko_as_fill_element "affField" "affJID")
                $(ducko_as_click_element_by_id '"affiliation-add-button"' settingsWin 'affiliation-add-button not found')
                set addDeadline to (current date) + 5
                repeat
                    delay 0.3
                    if (my findByAttr(settingsWin, "AXIdentifier", rowId, 0, 30)) is not missing value then exit repeat
                    set membersError to my findByAttr(settingsWin, "AXIdentifier", "affiliation-error", 0, 30)
                    if membersError is not missing value then return "ERROR: " & (value of membersError)
                    if (current date) > addDeadline then return "ERROR: no row for " & affJID & " appeared"
                end repeat
            end if
$(ducko_as_pick_popup_item 'roleId' settingsWin 'roleTitle' "role" "$ROW_DROPPED")
            if $ROW_DROPPED then return "dropped"
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

if [[ "$RESULT" != ok && "$RESULT" != dropped ]]; then
    echo "$RESULT" >&2
    exit 1
fi
case "$FINISH" in
    --save)   "$SCRIPT_DIR/ducko-room-config-save.sh" "$ROOM_JID" ;;
    --cancel) "$SCRIPT_DIR/ducko-room-config-save.sh" "$ROOM_JID" --cancel ;;
    *)
        if [[ "$RESULT" == dropped ]]; then
            echo "Dropped $AFF_JID, added since the window loaded, from $ROOM_JID's Room Settings; there is nothing to send for it"
        else
            echo "Picked $ROLE_TITLE for $AFF_JID in $ROOM_JID; Save the window to send it"
        fi
        ;;
esac
