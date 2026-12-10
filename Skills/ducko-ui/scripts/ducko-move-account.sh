#!/bin/bash
# Move an account one place up or down in Preferences > Accounts through its row's context menu.
# Opens Preferences on the Accounts tab, selects the account row and chooses Move Up or Move Down.
# Succeeds once the list shows the account one place further, and prints the accounts in their new order.
# Fails when the item is greyed out, as Move Up is on the first account and Move Down on the last.
# Usage: ducko-move-account.sh ACCOUNT_JID <up|down>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

usage() {
    echo "Usage: ducko-move-account.sh ACCOUNT_JID <up|down>" >&2
    exit 1
}

[[ $# -eq 2 ]] || usage
ACCOUNT_JID="$1"
case "$2" in
    up) MENU_ITEM="Move Up" STEP=-1 ;;
    down) MENU_ITEM="Move Down" STEP=1 ;;
    *) usage ;;
esac

"$SCRIPT_DIR/ducko-preferences.sh" > /dev/null
"$SCRIPT_DIR/ducko-preferences-tab.sh" Accounts > /dev/null
sleep 0.5

RESULT=$(osascript - "$ACCOUNT_JID" "$STEP" << APPLESCRIPT
$(ducko_as_handlers)
on accountRowOrder(tableElem)
    tell application "System Events"
        set rowOrder to {}
        repeat with r in (rows of tableElem)
            set rowItem to my findAccountRow(r, "", 0, 6)
            if rowItem is not missing value then
                set end of rowOrder to (value of attribute "AXIdentifier" of rowItem)
            end if
        end repeat
        return rowOrder
    end tell
end accountRowOrder

on indexOfItem(theItem, theList)
    repeat with i from 1 to count of theList
        if my isExactly(item i of theList, theItem) then return i
    end repeat
    return 0
end indexOfItem

on run argv
    set accountJid to item 1 of argv
    set stepBy to (item 2 of argv) as integer
    set rowId to "account-row-" & accountJid
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
$(ducko_as_select_account_row accountJid)
        set tableElem to value of attribute "AXParent" of rowElem
        set startIndex to my indexOfItem(rowId, my accountRowOrder(tableElem))
        if startIndex is 0 then return "ERROR: account row not found in the list"
        tell process "DuckoUITest"
$(ducko_as_click_context_menu_item "$MENU_ITEM" acctRow prefsWin "$MENU_ITEM is not available for this account" continue)
        end tell
        repeat 20 times
            delay 0.25
            set rowOrder to my accountRowOrder(tableElem)
            if my indexOfItem(rowId, rowOrder) is (startIndex + stepBy) then
                set listing to ""
                repeat with rowName in rowOrder
                    set listing to listing & (my idSuffix("account-row-", rowName)) & linefeed
                end repeat
                return "LIST:" & listing
            end if
        end repeat
        return "ERROR: the account did not move"
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    LIST:*) echo "Account moved, accounts now in this order:"; printf '%s\n' "${RESULT#LIST:}" ;;
    *)      echo "$RESULT" >&2; exit 1 ;;
esac
