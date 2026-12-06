#!/bin/bash
# Step the find bar of the frontmost Ducko window, the chat window or Chat History, with Edit ▸ Find Next (Cmd+G) or
# Edit ▸ Find Previous (Shift+Cmd+G), and print the count the bar then shows. In the chat window, the next match is the
# next older one. The find bar has to be showing matches already (ducko-search.sh QUERY). Fails when the count does not
# move, unless there is only one match to step to.
# Usage: ducko-find-step.sh next|previous
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

DIRECTION="${1:-}"
if [[ "$DIRECTION" != next && "$DIRECTION" != previous ]]; then
    echo "Usage: ducko-find-step.sh next|previous" >&2
    exit 1
fi

RESULT=$(osascript - "$DIRECTION" << APPLESCRIPT
$(ducko_as_handlers)

on run argv
    set direction to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
$(ducko_as_require_find_window)
$(ducko_as_find_element_by_id '"message-search-count"' frontWin 'the find bar shows no matches; search first with ducko-search.sh QUERY' countText)
            set countBefore to value of countText
            if countBefore ends with "/1" then return "COUNT:" & countBefore
            if direction is "next" then
                keystroke "g" using command down
            else
                keystroke "g" using {command down, shift down}
            end if
            -- Chat History loads the day of the match first, so the count can change a moment later.
            set stepDeadline to (current date) + 5
            repeat
                delay 0.3
$(ducko_as_find_scene_window_expr "sceneId" "searchWin")
                if searchWin is not missing value then
                    set countText to my findByAttr(searchWin, "AXIdentifier", "message-search-count", 0, 30)
                    if countText is not missing value then
                        set countAfter to value of countText
                        if countAfter is not countBefore then return "COUNT:" & countAfter
                    end if
                end if
                if (current date) > stepDeadline then return "ERROR: the count stayed at " & countBefore
            end repeat
        end tell
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    COUNT:*) echo "Match: ${RESULT#COUNT:}" ;;
    *)       echo "$RESULT" >&2; exit 1 ;;
esac
