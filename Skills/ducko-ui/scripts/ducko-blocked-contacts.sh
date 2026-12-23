#!/bin/bash
# Open the Blocked Contacts sheet from Preferences > Accounts, or act on the open sheet.
# Usage: ducko-blocked-contacts.sh <open [ACCOUNT_JID]|list|add JID|remove JID>
#   open:        open the sheet with Manage… in the account's Blocked contacts row and wait for its list to load.
#                ACCOUNT_JID defaults to the first account in the list
#   list:        print the addresses the sheet lists, one per line
#   add JID:     block JID (a full JID blocks one device of the contact) and wait for its row
#   remove JID:  press the row's Unblock button and wait for the row to go
#
# `open` needs the account connected, since Manage… is enabled only then. The other actions need the sheet already
# open.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-blocked-contacts.sh <open [ACCOUNT_JID]|list|add JID|remove JID>"
ACTION="${1:-}"
ACCOUNT=""
ADDRESS=""

if [[ $# -gt 2 ]]; then echo "$USAGE" >&2; exit 1; fi
case "$ACTION" in
    open)
        ACCOUNT="${2:-}" ;;
    list)
        if [[ -n "${2:-}" ]]; then echo "$USAGE" >&2; exit 1; fi ;;
    add|remove)
        ADDRESS="${2:-}"
        if [[ -z "$ADDRESS" ]]; then echo "Usage: ducko-blocked-contacts.sh $ACTION JID" >&2; exit 1; fi ;;
    *)
        echo "$USAGE" >&2; exit 1 ;;
esac

if [[ "$ACTION" == open ]]; then
    "$SCRIPT_DIR/ducko-preferences.sh" > /dev/null
    "$SCRIPT_DIR/ducko-preferences-tab.sh" Accounts > /dev/null
fi

RESULT=$(osascript - "$ACTION" "$ACCOUNT" "$ADDRESS" << APPLESCRIPT
$(ducko_as_handlers)
on blockedContactsWindow()
    tell application "System Events"
        repeat with win in (windows of process "DuckoUITest")
            if (my findInSheets(win, "blocked-contacts-view")) is not missing value then return contents of win
        end repeat
    end tell
    return missing value
end blockedContactsWindow

on run argv
    set blockAction to item 1 of argv
    set acct to item 2 of argv
    set blockJID to item 3 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        if blockAction is "open" then
$(ducko_as_click_account_control '"account-blocked-manage-button"' acct "Manage… in the Blocked contacts row")
$(ducko_as_await_element '"blocked-contacts-content"' prefsWin sheets 10 'the Blocked Contacts sheet did not finish loading' blockedContent)
            return "ok"
        end if

        set prefsWin to my blockedContactsWindow()
        if prefsWin is missing value then return "ERROR: Blocked Contacts sheet not open (run ducko-blocked-contacts.sh open first)"

        if blockAction is "list" then
            set entryList to ""
            repeat with entryId in (my collectIdentifiers(prefsWin, "blocked-contact-", 0, 30))
                set entryList to entryList & (my idSuffix("blocked-contact-", entryId)) & linefeed
            end repeat
            return "LIST:" & entryList
        end if

        set rowId to "blocked-contact-" & blockJID
        tell process "DuckoUITest"
            if blockAction is "add" then
$(ducko_as_raise_scene_window "$DUCKO_SETTINGS_SCENE" "Preferences window not found" "prefsWin")
$(ducko_as_fill_field_by_id '"block-address-field"' 'prefsWin' 'blockJID' 'block-address-field not found')
$(ducko_as_click_element_by_id '"block-address-button"' 'prefsWin' 'block-address-button not found')
            else
$(ducko_as_click_element_by_id '"unblock-button-" & blockJID' 'prefsWin' 'no Unblock button for that address')
            end if
        end tell

        set deadline to (current date) + 10
        repeat until (current date) > deadline
            delay 0.5
            set rowShown to (my findInSheets(prefsWin, rowId)) is not missing value
            -- Looked for after the row, since a connection lost during the change hides every row and shows the error.
            set errorText to my findInSheets(prefsWin, "blocked-contacts-error")
            if errorText is not missing value then return "ERROR: " & (value of errorText)
            -- A closed sheet lists no row either.
            if (my findInSheets(prefsWin, "blocked-contacts-view")) is missing value then return "ERROR: the Blocked Contacts sheet closed before the change showed"
            if rowShown is (blockAction is "add") then return "ok"
        end repeat
        if blockAction is "add" then return "ERROR: no row for the address appeared"
        return "ERROR: the row for the address stayed"
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    LIST:*) ENTRIES="${RESULT#LIST:}"; [[ -z "$ENTRIES" ]] || printf '%s\n' "$ENTRIES" ;;
    ok)     echo "Blocked Contacts action '$ACTION' ${ACCOUNT:+for $ACCOUNT }${ADDRESS:+for $ADDRESS }succeeded" ;;
    *)      echo "$RESULT" >&2; exit 1 ;;
esac
