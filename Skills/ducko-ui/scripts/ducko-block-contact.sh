#!/bin/bash
# Block or unblock a contact through its row's context menu. Block… asks first, and the script confirms Block in the
# dialog. Unblock acts at once. Succeeds once the row's accessibility value, read from the row found again on each look,
# shows the change, which happens after the server confirms. A value that cannot be read keeps the script waiting. Fails
# with the Contacts window's notice when the app reports a failure. A contact shown in two groups is the same contact on
# the same account, so its first row is used.
# Usage: ducko-block-contact.sh block|unblock <ID>
#   ID: The row's JID, or {jid}|{account-jid} for a contact on more than one account, matched exactly
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

usage() {
    echo "Usage: ducko-block-contact.sh block|unblock <ID>" >&2
    exit 1
}

[[ $# -eq 2 ]] || usage
case "$1" in
    block) ITEM="Block…"; MISSING_ITEM="is the contact blocked already?"; DONE="Blocked" ;;
    unblock) ITEM="Unblock"; MISSING_ITEM="is the contact blocked at all?"; DONE="Unblocked" ;;
    *) usage ;;
esac
ACTION="$1"
ROW_ID="$2"
ducko_require_single_app

RESULT=$(osascript - "$ACTION" "$ROW_ID" << APPLESCRIPT
$(ducko_as_handlers)

-- "blocked" when the accessibility value of the row starts with "Blocked", as it does for a blocked contact, and
-- "not blocked" when it does not. "unknown" when the value cannot be read, which says nothing about the outcome.
on rowBlockState(contactRow)
    tell application "System Events"
        try
            set rowValue to value of contactRow
        on error
            return "unknown"
        end try
    end tell
    -- A row with no marks and no activity has an empty value.
    if rowValue is missing value then return "not blocked"
    if my startsExactly(rowValue as text, "Blocked") then return "blocked"
    return "not blocked"
end rowBlockState

on run argv
    set blockAction to item 1 of argv
    set rowID to item 2 of argv
    set targetId to "contact-row-" & rowID
    set wantsBlocked to (blockAction is "block")
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "contacts" "Contacts window not found" "contactWin")
            -- A leftover confirmation would otherwise be the one the confirm step presses.
            if (count of sheets of contactWin) > 0 then return "ERROR: a dialog is already open in the Contacts window"
            -- A leftover notice would otherwise read as the outcome of this step.
            if (my findByAttr(contactWin, "AXIdentifier", "roster-notice", 0, 30)) is not missing value then return "ERROR: the Contacts window already shows a notice; dismiss it with ducko-dismiss-roster-notice.sh"
            $(ducko_as_find_element_by_id 'targetId' 'contactWin' 'contact row not found for " & rowID & "' 'targetRow')
            $(ducko_as_click_context_menu_item "$ITEM" 'targetRow' 'contactWin' "$ITEM menu item not found ($MISSING_ITEM)" continue direct)
            if wantsBlocked then
$(ducko_as_confirm_in_dialog contactWin "Block" "block")
            end if
            -- The row is found again on each pass, since the list redraws it once the server confirms. Only a value
            -- read from it counts as the outcome.
            set settleDeadline to (current date) + 10
            repeat
                delay 0.5
$(ducko_as_find_scene_window "contacts" "contactWin")
                if contactWin is missing value then return "ERROR: the Contacts window closed"
$(ducko_as_return_notice contactWin '"roster-notice"' "the Contacts window shows a notice")
                set targetRow to my findByAttr(contactWin, "AXIdentifier", targetId, 0, 30)
                if targetRow is missing value then
                    set outcomeMessage to "the row for " & rowID & " is gone"
                else
                    set blockState to my rowBlockState(targetRow)
                    if blockState is "unknown" then
                        set outcomeMessage to "the value of the row for " & rowID & " cannot be read"
                    else if (blockState is "blocked") is wantsBlocked then
                        return "ok"
                    else if wantsBlocked then
                        set outcomeMessage to "the row does not show " & rowID & " as blocked"
                    else
                        set outcomeMessage to "the row still shows " & rowID & " as blocked"
                    end if
                end if
                if (current date) > settleDeadline then return "ERROR: " & outcomeMessage
            end repeat
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "$DONE $ROW_ID"
