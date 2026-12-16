#!/bin/bash
# Save a room's Room Settings window, or close it with Cancel. Opens the window first, or brings forward the one open
# with its pending edits. Succeeds once the window has closed. Fails with the window's error when it shows one, or when
# Save is disabled.
# Save sends the configuration and the role changes picked in Members, and the window can't be closed until it ends.
# Cancel sends nothing, except that a room this app has just created is unlocked with the server's defaults.
#
# SwiftUI may drop the identifier of a button carrying `.keyboardShortcut(.defaultAction)`. Where it does, Save is
# pressed by its title. On macOS 27, where System Events reads no title on such a button, Save is pressed with Return
# in the raised window. Cancel likewise falls back to its title, then to Escape.
# Usage: ducko-room-config-save.sh ROOM_JID [--cancel]
#   ROOM_JID: The JID of the room (its row must be visible in the Rooms section unless its Room Settings window is open)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-room-config-save.sh ROOM_JID [--cancel]"
ROOM_JID="${1:-}"
case "${2:-}" in
    "") MODE=save ;;
    --cancel) MODE=cancel ;;
    *) echo "$USAGE" >&2; exit 1 ;;
esac
if [[ -z "$ROOM_JID" || $# -gt 2 ]]; then
    echo "$USAGE" >&2
    exit 1
fi

"$SCRIPT_DIR/ducko-room-settings.sh" "$ROOM_JID" > /dev/null

RESULT=$(osascript - "$ROOM_JID" "$MODE" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set roomJID to item 1 of argv
    set saveMode to item 2 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
$(ducko_as_raise_room_settings roomJID 'no Room Settings window is open for " & roomJID & "')
            if saveMode is "save" then
                set closeButton to my findByAttr(settingsWin, "AXIdentifier", "room-settings-save", 0, 30)
                if closeButton is missing value then set closeButton to my findButtonByLabel(settingsWin, "Save", 0, 30)
                -- Return presses Save as the default button, which does nothing while Save is disabled.
                if closeButton is missing value then
                    keystroke return
                else
                    if not (enabled of closeButton) then return "ERROR: Save is disabled; is a required field empty?"
                    click closeButton
                end if
            else
                set closeButton to my findByAttr(settingsWin, "AXIdentifier", "room-settings-cancel", 0, 30)
                if closeButton is missing value then set closeButton to my findButtonByLabel(settingsWin, "Cancel", 0, 30)
                if closeButton is missing value then
                    key code 53
                else
                    click closeButton
                end if
            end if
$(ducko_as_await_window_closed settingsPrefix '"room-settings-error"' 20 "the Room Settings window stayed open" content settingsAccount)
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

if [[ "$MODE" == save ]]; then
    ducko_check_result "$RESULT" "Room settings saved for $ROOM_JID"
else
    ducko_check_result "$RESULT" "Room settings closed without saving for $ROOM_JID"
fi
