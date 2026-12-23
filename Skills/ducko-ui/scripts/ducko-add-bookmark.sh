#!/bin/bash
# Add a bookmark via the Bookmarks window.
# Opens the Bookmarks window first (via script composition), clicks "Add Bookmark",
# fills in the room JID and optional nickname, sets auto-join, then confirms.
# Succeeds once the Add Bookmark sheet has closed and the bookmark has a row in the Bookmarks window, and fails with
# the sheet's error when it shows one.
# Usage: ducko-add-bookmark.sh [--autojoin] ROOM_JID [NICKNAME] [ACCOUNT]
#   ROOM_JID: pasted, which replaces the clipboard.
#   --autojoin: leave the sheet's auto-join on, so the app joins the room on every connect and creates it when it
#               does not exist. Without it the script turns auto-join off.
#   ACCOUNT: optional account label to select in the account picker, which is shown only when more than one account
#            is enabled. It matches the row named ACCOUNT, else the one row containing it.
#   NICKNAME: pass "" to keep the chosen account's default.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

AUTOJOIN=off
if [[ "${1:-}" == --autojoin ]]; then
    AUTOJOIN=on
    shift
fi
ROOM_JID="${1:?Usage: ducko-add-bookmark.sh [--autojoin] ROOM_JID [NICKNAME] [ACCOUNT]}"
NICKNAME="${2:-}"
ACCOUNT="${3:-}"

"$SCRIPT_DIR/ducko-bookmarks.sh" > /dev/null

RESULT=$(osascript - "$ROOM_JID" "$NICKNAME" "$ACCOUNT" "$AUTOJOIN" << APPLESCRIPT
$(ducko_as_handlers)

on run argv
    set roomJid to item 1 of argv
    set nick to item 2 of argv
    set acct to item 3 of argv
    set wantedAutojoin to 0
    if item 4 of argv is "on" then set wantedAutojoin to 1
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_find_scene_window "bookmarks" "bookmarksWin")
            if bookmarksWin is missing value then return "ERROR: Bookmarks window not found"
            $(ducko_as_require_front_window "bookmarksWin" "the Bookmarks window")
            $(ducko_as_click_element_by_id '"add-bookmark-button"' 'bookmarksWin' 'add-bookmark-button not found')
            $(ducko_as_await_element '"bookmark-jid-field"' bookmarksWin sheets 5 'bookmark-jid-field not found' jidField)
            $(ducko_as_paste_into_element "jidField" "roomJid")
            -- Pick the account before the nickname: switching accounts refills a nickname the sheet filled in.
$(ducko_as_pick_account '"bookmark-account-picker"' bookmarksWin acct)
            if nick is not "" then
                $(ducko_as_fill_field_by_id '"bookmark-nickname-field"' 'bookmarksWin' 'nick' 'bookmark-nickname-field not found')
            end if
            set autojoinToggle to my findInSheets(bookmarksWin, "bookmark-autojoin-toggle")
            if autojoinToggle is missing value then return "ERROR: bookmark-autojoin-toggle not found"
            if (value of autojoinToggle) as integer is not wantedAutojoin then
                click autojoinToggle
                delay 0.2
                if (value of autojoinToggle) as integer is not wantedAutojoin then return "ERROR: bookmark-autojoin-toggle did not change"
            end if
            -- Another room bookmarked by mistake would be joined on every connect with auto-join on. The field is found
            -- again, since the account picker can appear meanwhile and shift what the earlier reference names.
            set jidField to my findInSheets(bookmarksWin, "bookmark-jid-field")
            if jidField is missing value then return "ERROR: bookmark-jid-field not found"
            $(ducko_as_await_field_value "jidField" "roomJid")
            -- Confirm has .defaultAction keyboard shortcut
            keystroke return
            set bookmarkRowId to "bookmark-row-" & roomJid
            $(ducko_as_await_sheet_closed bookmarksWin bookmarks '"bookmark-jid-field"' '"add-bookmark-error"' 10 "the Add Bookmark sheet stayed open")
            -- A room bookmarked on several accounts lists rows whose identifiers carry the account (bookmark-row-{jid}|{account-jid}).
            set deadline to (current date) + 5
            repeat
                if (my findByAttr(bookmarksWin, "AXIdentifier", bookmarkRowId, 0, 30)) is not missing value then return "ok"
                if (count of (my collectIdentifiers(bookmarksWin, bookmarkRowId & "|", 0, 30))) > 0 then return "ok"
                if (current date) > deadline then return "ERROR: no row for " & roomJid & " appeared in the Bookmarks window"
                delay 0.5
            end repeat
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Bookmark added for $ROOM_JID${ACCOUNT:+ on $ACCOUNT}, auto-join $AUTOJOIN"
