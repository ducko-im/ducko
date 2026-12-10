#!/bin/bash
# Open the Add Contact window (Contact menu, ⌘D, from any window), fill in a JID, optionally pick the account and the
# group, and submit. Succeeds once the window has closed, and fails with the window's error when it shows one.
# A change the server left unconfirmed closes it too, with a roster notice on Contacts.
# Usage: ducko-add-contact.sh [--group NAME | --new-group NAME] JID [ACCOUNT]
#   --group: an existing group of the account, picked by its exact name in the Group pop-up. A name only a built-in
#            item has, such as None, stops the script, and so does a group named None or New Group…, since its name
#            matches the built-in item too
#   --new-group: a group to create, typed into the field the pop-up's New Group… item reveals
#   ACCOUNT: optional account label to select in the account picker, which is shown only when more than one account
#            is enabled. It matches the row named ACCOUNT, else the one row containing it
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-add-contact.sh [--group NAME | --new-group NAME] JID [ACCOUNT]"
GROUP=""
NEW_GROUP=""
while [[ "${1:-}" == --group || "${1:-}" == --new-group ]]; do
    if [[ "$1" == --group ]]; then
        GROUP="${2:?$USAGE}"
    else
        NEW_GROUP="${2:?$USAGE}"
    fi
    shift 2
done
if [[ -n "$GROUP" && -n "$NEW_GROUP" ]]; then
    echo "$USAGE" >&2
    exit 1
fi
JID="${1:?$USAGE}"
ACCOUNT="${2:-}"

RESULT=$(osascript - "$JID" "$ACCOUNT" "$GROUP" "$NEW_GROUP" << APPLESCRIPT
$(ducko_as_handlers)

on run argv
    set jid to item 1 of argv
    set acct to item 2 of argv
    set groupName to item 3 of argv
    set newGroupName to item 4 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            keystroke "d" using command down
            $(ducko_as_await_scene_window "add-contact" 5 "the Add Contact window did not open" addWin)
            $(ducko_as_await_element '"add-contact-jid-field"' addWin window 5 'add-contact-jid-field not found' jidField)
            $(ducko_as_fill_element "jidField" "jid")
$(ducko_as_pick_account '"add-contact-account-picker"' addWin acct)
            if groupName is not "" or newGroupName is not "" then
                set wantedGroupItem to groupName
                if newGroupName is not "" then set wantedGroupItem to "New Group…"
$(ducko_as_pick_group '"add-contact-group-picker"' addWin wantedGroupItem '(newGroupName is not "")')
                if newGroupName is not "" then
$(ducko_as_await_element '"add-contact-new-group-field"' addWin window 5 'add-contact-new-group-field not found' groupField)
$(ducko_as_fill_element "groupField" "newGroupName")
                end if
            end if
            -- Add Contact has .defaultAction keyboard shortcut
            keystroke return
            $(ducko_as_await_window_closed add-contact '"add-contact-error"' 10 "the Add Contact window stayed open")
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Contact added: $JID${ACCOUNT:+ on $ACCOUNT}${GROUP:+ in $GROUP}${NEW_GROUP:+ in new group $NEW_GROUP}"
