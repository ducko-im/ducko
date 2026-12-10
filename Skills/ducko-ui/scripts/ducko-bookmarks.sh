#!/bin/bash
# Open the Bookmarks window from the File menu (⌘⇧B), which works from any window, unless it is open already, and raise
# it. Succeeds once the window shows its Add Bookmark button.
# Usage: ducko-bookmarks.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

RESULT=$(osascript << APPLESCRIPT
$(ducko_as_handlers)
on run
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_find_scene_window "bookmarks" "bookmarksWin")
            if bookmarksWin is missing value then
                keystroke "b" using {command down, shift down}
                $(ducko_as_await_scene_window "bookmarks" 5 "the Bookmarks window did not open" bookmarksWin)
            end if
            $(ducko_as_raise_scene_window "bookmarks" "Bookmarks window not found" "bookmarksWin")
            $(ducko_as_await_element '"add-bookmark-button"' bookmarksWin window 5 'add-bookmark-button not found' addButton)
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Bookmarks window opened"
