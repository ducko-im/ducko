#!/bin/bash
# Invite a user to a room via its context menu, which opens the room's Invite window.
# Succeeds once the Invite window has closed, and fails with the window's error when it shows one. A room listed for
# more than one account stops without opening a menu, since the row the menu opens on would then be a guess.
# Usage: ducko-invite-user.sh ROOM_JID INVITEE_JID
#   ROOM_JID:    The JID of the room (must be visible in the Rooms section)
#   INVITEE_JID: The JID of the user to invite
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

if [[ $# -lt 2 ]]; then
    echo "Usage: ducko-invite-user.sh ROOM_JID INVITEE_JID" >&2
    exit 1
fi

ROOM_JID="$1"
INVITEE_JID="$2"

RESULT=$(osascript - "$ROOM_JID" "$INVITEE_JID" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set roomJID to item 1 of argv
    set inviteeJID to item 2 of argv
    set targetId to "room-row-" & roomJID
    -- Each room has an Invite window of its own, whose content carries invite-window-{room-jid}|{account-jid}.
    set invitePrefix to "invite-window-" & roomJID & "|"
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "contacts" "Contacts window not found" "contactWin")
            -- A room listed for several accounts has a row with this identifier for each, so the menu would open on a guess.
            if my countOf(targetId, my collectIdentifiers(contactWin, targetId, 0, 30)) > 1 then return "ERROR: " & roomJID & " is listed for more than one account"
            $(ducko_as_find_element_by_id 'targetId' 'contactWin' 'room row not found for " & roomJID & "' 'targetRow')
            $(ducko_as_click_context_menu_item "Invite User…" targetRow contactWin "Invite User… menu item not found" continue)
            $(ducko_as_await_content_window invitePrefix '""' 5 "the Invite window did not open" "the room has an Invite window open on several accounts" inviteWin inviteId)
            set inviteAccount to my idSuffix(invitePrefix, inviteId)
            $(ducko_as_require_front_window "inviteWin" "the Invite window")
            $(ducko_as_await_element '"invite-user-jid-field"' inviteWin window 5 'JID field not found in the Invite window' inviteField)
            $(ducko_as_fill_element "inviteField" "inviteeJID")
            -- Invite has .defaultAction keyboard shortcut
            keystroke return
            $(ducko_as_await_window_closed invitePrefix '"invite-user-error"' 10 "the Invite window stayed open" content inviteAccount)
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Invited $INVITEE_JID to $ROOM_JID"
