#!/bin/bash
# Click a picture in the active chat window, and wait until Quick Look shows it. A picture that waits for the reader's click
# (attachment-load-image) is not one of them: load it with ducko-transfer-button.sh first.
# Usage: ducko-open-picture.sh [TEXT]
#   No args:   the bottom-most picture
#   TEXT:      the picture of the first message showing TEXT (e.g. the file name)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

# Waits up to $1 seconds for the Quick Look panel, and prints the name of the file it shows, or nothing.
shown_file() {
    osascript - "$1" << 'APPLESCRIPT'
on run argv
    tell application "System Events" to tell process "DuckoUITest"
        set deadline to (current date) + ((item 1 of argv) as integer)
        repeat
            try
                return value of static text 1 of window "Quick Look"
            end try
            if (current date) > deadline then return ""
            delay 0.3
        end repeat
    end tell
end run
APPLESCRIPT
}

if [[ -n "$(shown_file 0)" ]]; then
    echo "ERROR: Quick Look is open already; close it with Escape first" >&2
    exit 1
fi

"$SCRIPT_DIR/ducko-transfer-button.sh" attachment-picture "Clicked the picture" "$@"

FILE_NAME="$(shown_file 10)"
if [[ -z "$FILE_NAME" ]]; then
    echo "ERROR: Quick Look did not open; a picture that still loads, or could not be loaded, opens nothing" >&2
    exit 1
fi
echo "Quick Look shows $FILE_NAME"
