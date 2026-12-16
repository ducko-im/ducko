#!/bin/bash
# Set one row of a room's Room Settings window. Opens the window first, or brings forward the one open with its pending
# edits, and switches to the row's tab, through ducko-room-settings-tab.sh. The change waits for Save
# (ducko-room-config-save.sh).
# Succeeds once the row shows the value. A password is typed into a secure field, whose value cannot be read back.
# Usage: ducko-room-setting.sh ROOM_JID <who-can-join|password|language> VALUE
#   who-can-join VALUE: anyone or members-only (Access tab)
#   password VALUE:     the new password, or "" for none, which presses Remove Password while the row offers it (Access tab)
#   language VALUE:     the item's title as the pop-up shows it, such as English, or None (General tab)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-room-setting.sh ROOM_JID <who-can-join|password|language> VALUE"
if [[ $# -ne 3 || -z "$1" ]]; then
    echo "$USAGE" >&2
    exit 1
fi

ROOM_JID="$1"
SETTING="$2"
VALUE="$3"

case "$SETTING" in
    who-can-join)
        TAB=Access
        case "$VALUE" in
            anyone)       VALUE="Anyone" ;;
            members-only) VALUE="Members only" ;;
            *)            echo "Usage: ducko-room-setting.sh ROOM_JID who-can-join <anyone|members-only>" >&2; exit 1 ;;
        esac ;;
    password) TAB=Access ;;
    language)
        TAB=General
        [[ -n "$VALUE" ]] || { echo "Usage: ducko-room-setting.sh ROOM_JID language <TITLE|None>" >&2; exit 1; } ;;
    *) echo "$USAGE" >&2; exit 1 ;;
esac

"$SCRIPT_DIR/ducko-room-settings-tab.sh" "$ROOM_JID" "$TAB" > /dev/null

RESULT=$(osascript - "$ROOM_JID" "$SETTING" "$VALUE" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set roomJID to item 1 of argv
    set settingName to item 2 of argv
    set settingValue to item 3 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
$(ducko_as_raise_room_settings roomJID 'no Room Settings window is open for " & roomJID & "')
            if settingName is "password" then
                -- A password the server did not send back leaves the field empty, so Remove Password clears it instead.
                set removeButton to missing value
                if settingValue is "" then set removeButton to my findByAttr(settingsWin, "AXIdentifier", "room-settings-remove-password", 0, 30)
                if removeButton is not missing value then
                    click removeButton
                else
                $(ducko_as_find_element_by_id '"room-settings-password"' settingsWin 'the Password row not found; does the room form have a password?' passwordField)
                $(ducko_as_fill_element "passwordField" "settingValue")
                end if
            else if settingName is "who-can-join" then
$(ducko_as_pick_popup_item '"room-settings-who-can-join"' settingsWin 'settingValue' "Who can join")
            else
$(ducko_as_pick_popup_item '"room-settings-language"' settingsWin 'settingValue' "Language")
            end if
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Set $SETTING in the Room Settings window of $ROOM_JID; Save the window to send it"
