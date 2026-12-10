#!/bin/bash
# Search the room directory from the Join Room window (File menu, ⌘⇧N), opening or raising it first: type the query
# into its search field and press Return. Prints the JID of each room found, or "0 results", once the window's
# channel-search-status has settled. Fails with the window's rate-limit notice when it shows one, and with the search's
# error when the status shows one.
# Usage: ducko-channel-search.sh QUERY
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

QUERY="${1:?Usage: ducko-channel-search.sh QUERY}"

RESULT=$(osascript - "$QUERY" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set query to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            -- Join Room works from any window, and brings an open Join Room window forward.
            keystroke "n" using {command down, shift down}
            $(ducko_as_await_scene_window "join-room" 5 "the Join Room window did not open" joinWin)
            $(ducko_as_raise_scene_window "join-room" "the Join Room window did not open" joinWin)

            set waitNotice to my findByAttr(joinWin, "AXIdentifier", "channel-search-wait", 0, 30)
            if waitNotice is not missing value then return "ERROR: " & (value of waitNotice)

            -- Typing the query ends any earlier search, which takes its status away until Return starts this one.
            $(ducko_as_fill_field_by_id '"channel-search-field"' 'joinWin' 'query' 'channel-search-field not found')
            $(ducko_as_await_field_value "fillTarget" "query")
            if (my findByAttr(joinWin, "AXIdentifier", "channel-search-status", 0, 30)) is not missing value then return "ERROR: an earlier search still shows its status"
            keystroke return

            set submittedAt to current date
            set statusText to ""
            repeat until (current date) > submittedAt + 20
                delay 0.5
                set waitNotice to my findByAttr(joinWin, "AXIdentifier", "channel-search-wait", 0, 30)
                if waitNotice is not missing value then return "ERROR: " & (value of waitNotice)
                set statusElem to my findByAttr(joinWin, "AXIdentifier", "channel-search-status", 0, 30)
                if statusElem is not missing value then
                    set statusText to (value of statusElem) as text
                    if statusText is not "Searching…" then exit repeat
                end if
            end repeat
            if statusText is "" then return "ERROR: Return in the search field started no search"
            if statusText is "Searching…" then return "ERROR: the channel search did not finish"

            set report to ""
            repeat with resultId in (my collectIdentifiers(joinWin, "channel-result-", 0, 30))
                set report to report & (my idSuffix("channel-result-", resultId)) & linefeed
            end repeat
            if report is "" then
                if statusText is not "No rooms found" then return "ERROR: " & statusText
                set report to "0 results" & linefeed
            end if
            return "REPORT:" & report
        end tell
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    REPORT:*) printf '%s\n' "${RESULT#REPORT:}" ;;
    *)        echo "$RESULT" >&2; exit 1 ;;
esac
