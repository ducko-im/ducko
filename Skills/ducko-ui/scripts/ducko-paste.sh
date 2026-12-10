#!/bin/bash
# Copy files or an image to the clipboard through ducko-pasteboard.swift, then press Cmd+V in the active chat tab's
# composer. Succeeds once the composer shows queued files. Refuses while files are queued already, which would hide
# whether the paste added any.
# Usage: ducko-paste.sh file PATH...   each file, as Finder's Copy puts it on the clipboard
#        ducko-paste.sh image PATH     the image's data alone, as a screenshot to the clipboard does
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

MODE="${1:-}"
if [[ "$MODE" != file && "$MODE" != image ]] || [[ $# -lt 2 ]] || [[ "$MODE" == image && $# -ne 2 ]]; then
    echo "Usage: ducko-paste.sh file PATH... | image PATH" >&2
    exit 1
fi

RESULT=$(osascript << APPLESCRIPT
$(ducko_as_handlers)
on run
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            if (my findByAttr(chatWin, "AXIdentifier", "pending-attachments", 0, 30)) is not missing value then return "ERROR: files are queued already"
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)
ducko_check_result "$RESULT" "Chat window ready" > /dev/null

swift "$SCRIPT_DIR/ducko-pasteboard.swift" "$@"

RESULT=$(osascript << APPLESCRIPT
$(ducko_as_handlers)
on run
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            $(ducko_as_find_element_by_id '"message-field"' 'chatWin' 'message-field not found in the chat window' 'messageField')
$(ducko_as_focus_element messageField)
            keystroke "v" using command down
$(ducko_as_await_element '"pending-attachments"' 'chatWin' 'window' 5 'the paste queued no files' 'pendingBar' '"chat"')
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Pasted into the composer"
