#!/bin/bash
# Attach a file via the attachment button in the active chat window.
# Opens the system file picker, fills it through ducko-file-panel.swift, and checks that it closed.
# Succeeds once the file is queued above the message field, and fails with the app's error when it refuses the file.
# Usage: ducko-attach.sh FILE_PATH
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

FILE_PATH="${1:?Usage: ducko-attach.sh FILE_PATH}"

# Resolve to absolute path
if [[ "$FILE_PATH" != /* ]]; then
    FILE_PATH="$(cd "$(dirname "$FILE_PATH")" && pwd)/${FILE_PATH##*/}"
fi

if [[ ! -f "$FILE_PATH" ]]; then
    echo "ERROR: File not found: $FILE_PATH" >&2
    exit 1
fi

RESULT=$(osascript << APPLESCRIPT
$(ducko_as_handlers)
on run
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5

        tell process "DuckoUITest"
            $(ducko_as_find_scene_window "chat" "chatWin")
            if chatWin is missing value then return "ERROR: chat window not found"
            set pendingBar to my findByAttr(chatWin, "AXIdentifier", "pending-attachments", 0, 30)
            set queuedCount to 0
            if pendingBar is not missing value then set queuedCount to count of (my collectStaticTexts(pendingBar, 0, 30))
            $(ducko_as_click_element_by_id '"attachment-button"' 'chatWin' "attachment-button not found")
            return "QUEUED:" & queuedCount
        end tell
    end tell
end run
APPLESCRIPT
)

PRIOR_COUNT=0
if [[ "$RESULT" == QUEUED:* ]]; then
    PRIOR_COUNT="${RESULT#QUEUED:}"
    RESULT=ok
fi
ducko_fill_open_panel "$RESULT" "$FILE_PATH"

RESULT=$(osascript - "${FILE_PATH##*/}" "$PRIOR_COUNT" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set fileName to item 1 of argv
    set priorCount to (item 2 of argv) as integer
    tell application "System Events"
        tell process "DuckoUITest"
            set startTime to (current date)
            repeat until (current date) > startTime + 5
$(ducko_as_find_scene_window "chat" "chatWin")
                if chatWin is not missing value then
                    -- Each queued file shows its name as the one text of its chip.
                    set pendingBar to my findByAttr(chatWin, "AXIdentifier", "pending-attachments", 0, 30)
                    if pendingBar is not missing value then
                        if (count of (my collectStaticTexts(pendingBar, 0, 30))) > priorCount then return "ok"
                    end if
                    -- An error left from an earlier try can still show, so the file gets a moment to appear first.
                    if (current date) > startTime + 1 then
                        set refusals to my messageTextsContaining(chatWin, "Could not attach " & fileName)
                        if (count of refusals) > 0 then return "ERROR: " & (value of item 1 of refusals)
                    end if
                end if
                delay 0.3
            end repeat
            return "ERROR: the file was not queued"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "File attached: $FILE_PATH"
