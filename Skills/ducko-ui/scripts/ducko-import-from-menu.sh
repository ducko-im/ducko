#!/bin/bash
# Open the Import from Adium window from File > Import from Adium… and wait for it. It discovers the Adium data when
# it opens, so the script runs only in the Lume VM, even with DUCKO_UI_HOST=1: on the Mac it would read the user's
# real Adium accounts and their keychain entries. Stage the data with ducko-import-account.sh seed first.
# Usage: ducko-import-from-menu.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm

if (( $# != 0 )); then
    echo "Usage: ducko-import-from-menu.sh" >&2
    exit 1
fi

RESULT=$(osascript << APPLESCRIPT
$(ducko_as_handlers)
on run
    tell application "System Events"
        if not (exists process "DuckoUITest") then return "ERROR: DuckoUITest is not running"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            try
                click menu item "Import from Adium…" of menu 1 of menu bar item "File" of menu bar 1
            on error
                return "ERROR: File > Import from Adium… not found"
            end try
            $(ducko_as_await_scene_window "import-adium" 10 "the Import from Adium window did not open" "importWin")
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Import from Adium window opened"
