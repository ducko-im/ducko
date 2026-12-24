#!/bin/bash
# Open the Join Room window (File menu, ⌘⇧N), fill in a room JID and nickname, and join.
# Succeeds once the window has closed and the room has a row in the contact list, and fails with the window's error
# when it shows one. A name without `@` joins a room of that name at the server's room service, so the script prints
# the JID of the row that appeared, or of the one listed row of that name when the room was joined already.
# The room chat opens in a separate window. A room the join created also opens its Room Settings window, which stays in
# front of the chat.
# Usage: ducko-join-room.sh ROOM_JID [NICKNAME] [ACCOUNT]
#   ROOM_JID: a room JID, lowercase and precomposed (NFC) as the app stores it, or a precomposed bare room name. Rows
#             are matched code point by code point, so a decomposed or fullwidth one finds no row and the script fails.
#             It is pasted, which replaces the clipboard.
#   ACCOUNT: optional account label to select in the account picker, which is shown only when more than one account
#            is enabled. It matches the row named ACCOUNT, else the one row containing it.
#   NICKNAME: pass "" to keep the chosen account's default.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

ROOM_JID="${1:?Usage: ducko-join-room.sh ROOM_JID [NICKNAME] [ACCOUNT]}"
NICKNAME="${2:-}"
ACCOUNT="${3:-}"

# The Join Room window trims the input, and turns a name without `@` into a JID at its room service: lowercased, with
# spaces turned into hyphens. The rows are matched exactly, so a bare name's row prefix gets the same changes. The
# AppleScript does the lowercasing.
ROOM_INPUT=$(ducko_trim "$ROOM_JID")
if [[ "$ROOM_INPUT" == *@* ]]; then
    IS_JID=true
    ROW_PREFIX="room-row-$ROOM_INPUT"
else
    IS_JID=false
    ROOM_INPUT="${ROOM_INPUT// /-}"
    ROW_PREFIX="room-row-$ROOM_INPUT@"
fi

RESULT=$(osascript - "$ROOM_INPUT" "$NICKNAME" "$ROW_PREFIX" "$IS_JID" "$ACCOUNT" << APPLESCRIPT
$(ducko_as_lowercase_handler)
$(ducko_as_handlers)

-- The room-row ids in the contact list of win that match the room, compared exactly: the id for a JID, or every id
-- starting with the name prefix for a bare name. A room open under two accounts lists two rows with the same id.
on roomRows(win, rowPrefix, isJid)
    set matches to {}
    tell application "System Events"
        set roomList to my findByAttr(win, "AXIdentifier", "contact-list", 0, 30)
        if roomList is missing value then return matches
        repeat with rowId in (my collectIdentifiers(roomList, rowPrefix, 0, 30))
            set rowText to contents of rowId
            if (not isJid) or (my isExactly(rowText, rowPrefix)) then set end of matches to rowText
        end repeat
    end tell
    return matches
end roomRows

on run argv
    set roomJid to item 1 of argv
    set nick to item 2 of argv
    set rowPrefix to item 3 of argv
    set isJid to my isExactly(item 4 of argv, "true")
    set acct to item 5 of argv
    if not isJid then set rowPrefix to my lowercasedText(rowPrefix)
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            -- The room rows are read from Contacts, not from the Join Room window.
            $(ducko_as_raise_scene_window "contacts" "Contacts window not found" "contactWin")
            -- A room JID needs only its own row, so only a bare name looks at the rows listed before the submit.
            set priorRows to {}
            if not isJid then set priorRows to my roomRows(contactWin, rowPrefix, isJid)
            keystroke "n" using {command down, shift down}
            $(ducko_as_await_scene_window "join-room" 5 "the Join Room window did not open" joinWin)
            $(ducko_as_await_element '"room-jid-field"' joinWin window 5 'room-jid-field not found' roomField)
            $(ducko_as_paste_into_element "roomField" "roomJid")
            -- Pick the account before the nickname: switching accounts refills a nickname the form filled in.
$(ducko_as_pick_account '"room-join-account-picker"' joinWin acct)
            if nick is not "" then
                $(ducko_as_fill_field_by_id '"room-nickname-field"' 'joinWin' 'nick' 'room-nickname-field not found')
            end if
            -- Another room joined by mistake would pass for this one when this one is listed already. The field is found
            -- again, since the account picker can appear meanwhile and shift what the earlier reference names.
            $(ducko_as_find_element_by_id '"room-jid-field"' 'joinWin' 'room-jid-field not found' 'roomField')
            $(ducko_as_await_field_value "roomField" "roomJid")
            -- Join has .defaultAction keyboard shortcut
            keystroke return
            $(ducko_as_await_window_closed join-room '"join-room-error"' 10 "the Join Room window stayed open")
            set deadline to (current date) + 5
            repeat
                set picked to my pickRoomRow(my roomRows(contactWin, rowPrefix, isJid), priorRows, isJid, ((current date) > deadline))
                if picked is "ambiguous" then return "ERROR: several rooms named " & roomJid & " are listed; pass the full room JID"
                if picked is "none" then return "ERROR: no row for " & roomJid & " appeared in the contact list"
                if picked is not "" then return "JOINED:" & (my idSuffix("room-row-", picked))
                delay 0.5
            end repeat
        end tell
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    JOINED:*) echo "Joined room ${RESULT#JOINED:}" ;;
    *)        echo "$RESULT" >&2; exit 1 ;;
esac
