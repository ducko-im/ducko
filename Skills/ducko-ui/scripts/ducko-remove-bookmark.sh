#!/bin/bash
# Remove a bookmark from the Bookmarks window.
# Opens the Bookmarks window first (via script composition), finds the bookmark row
# by its AXIdentifier, then clicks that row's remove button.
# Succeeds once the row is gone, since the app removes the bookmark only after the server confirms, and fails with the
# window's error when the removal failed.
#
# Walks the window via findByAttr rather than `entire contents`, which collapses
# on the nested bookmark list on macOS 26.
# Usage: ducko-remove-bookmark.sh ROOM_JID [ACCOUNT_JID]
#   ACCOUNT_JID: the account whose bookmark to remove, needed only when the room is bookmarked on several accounts.
#                Their rows then carry the account in their identifier (bookmark-row-{jid}|{account-jid}).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

ROOM_JID="${1:?Usage: ducko-remove-bookmark.sh ROOM_JID [ACCOUNT_JID]}"
ACCOUNT="${2:-}"

"$SCRIPT_DIR/ducko-bookmarks.sh" > /dev/null

RESULT=$(osascript - "$ROOM_JID" "$ACCOUNT" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set roomJID to item 1 of argv
    set acct to item 2 of argv
    set targetRowId to "bookmark-row-" & roomJID
    if acct is not "" then set targetRowId to targetRowId & "|" & acct
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_find_scene_window "bookmarks" "bookmarksWin")
            if bookmarksWin is missing value then return "ERROR: Bookmarks window not found"
            set bookmarkRow to my findByAttr(bookmarksWin, "AXIdentifier", targetRowId, 0, 30)
            if bookmarkRow is missing value then
                if acct is "" then return "ERROR: bookmark not found for " & roomJID & " (a room bookmarked on several accounts needs ACCOUNT_JID)"
                return "ERROR: bookmark not found for " & roomJID & " on " & acct & " (ACCOUNT_JID applies only to a room bookmarked on several accounts)"
            end if
            set removeBtn to my findByAttr(bookmarkRow, "AXIdentifier", "remove-bookmark-button", 0, 30)
            if removeBtn is missing value then return "ERROR: remove button not found"
            click removeBtn
            -- A missing row counts only while the Bookmarks window is still open, since a closed window lists nothing.
            set deadline to (current date) + 10
            repeat until (current date) > deadline
                delay 0.5
$(ducko_as_find_scene_window "bookmarks" "bookmarksWin")
                if bookmarksWin is missing value then return "ERROR: the Bookmarks window closed before the row went"
                set rowIsGone to (my findByAttr(bookmarksWin, "AXIdentifier", targetRowId, 0, 30)) is missing value
                -- Looked for after the row, since a connection lost during the removal hides every row and shows the error.
                set removeError to my findByAttr(bookmarksWin, "AXIdentifier", "remove-bookmark-error", 0, 30)
                if removeError is not missing value then return "ERROR: " & (value of removeError as text)
                if rowIsGone then return "ok"
            end repeat
            return "ERROR: the bookmark row is still listed"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Bookmark removed for $ROOM_JID${ACCOUNT:+ on $ACCOUNT}"
