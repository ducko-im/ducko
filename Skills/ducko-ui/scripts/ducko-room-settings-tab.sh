#!/bin/bash
# Switch to a tab in a room's Room Settings window. Opens the window first, or brings forward the one open with its
# pending edits, through ducko-room-settings.sh. With --more-options, also expand the More Options section of the
# Access tab. An expanded section stays expanded when it shows a disclosure triangle. Without one its header toggles
# it, so pass --more-options once per window.
#
# The tabs are a SwiftUI Picker: `.tabs` style on macOS 27, `.segmented` below.
# Either way the segments expose their label through AXDescription and leave
# AXTitle/name empty, so the lookup matches on that attribute.
# Usage: ducko-room-settings-tab.sh ROOM_JID <General|Access|Members> [--more-options]
#   ROOM_JID: The JID of the room whose window to use
#   --more-options: only with Access
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-room-settings-tab.sh ROOM_JID <General|Access|Members> [--more-options]"
ROOM_JID="${1:-}"
TAB="${2:-}"
MORE_OPTIONS="${3:-}"

case "$TAB" in
    General|Access|Members) ;;
    *) echo "$USAGE" >&2; exit 1 ;;
esac
if [[ -z "$ROOM_JID" || $# -gt 3 ]] || [[ -n "$MORE_OPTIONS" && ( "$MORE_OPTIONS" != --more-options || "$TAB" != Access ) ]]; then
    echo "$USAGE" >&2
    exit 1
fi

"$SCRIPT_DIR/ducko-room-settings.sh" "$ROOM_JID" > /dev/null

RESULT=$(osascript - "$ROOM_JID" "$TAB" "$MORE_OPTIONS" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set roomJID to item 1 of argv
    set tabName to item 2 of argv
    set moreOptions to item 3 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
$(ducko_as_raise_room_settings roomJID 'no Room Settings window is open for " & roomJID & "')
            set tabSeg to my findByAttr(settingsWin, "AXDescription", tabName, 0, 30)
            if tabSeg is missing value then return "ERROR: tab " & tabName & " not found in the Room Settings window"
            click tabSeg
            delay 0.5
            if moreOptions is not "" then
$(ducko_as_expand_section '"room-settings-more-options"' settingsWin "More Options")
            end if
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Switched to tab: $TAB${MORE_OPTIONS:+ with More Options expanded}"
