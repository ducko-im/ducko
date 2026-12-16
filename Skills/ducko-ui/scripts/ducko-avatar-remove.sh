#!/bin/bash
# Remove the current avatar through the account's My Profile window.
# Opens the window with ducko-profile.sh, waits for the profile to load, and clicks "Remove", which shows only while
# the profile has a photo.
#
# Walks the window via findByAttr rather than `entire contents`, which collapses on the nested profile form on macOS 26.
# Usage: ducko-avatar-remove.sh ACCOUNT_JID
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

ACCOUNT="${1:?Usage: ducko-avatar-remove.sh ACCOUNT_JID}"

"$SCRIPT_DIR/ducko-profile.sh" "$ACCOUNT" > /dev/null

RESULT=$(osascript - "$ACCOUNT" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set accountJid to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            -- ducko-profile.sh left the window for the account in front.
$(ducko_as_require_profile_window)
            -- Change Photo and Remove stay disabled until the profile has loaded.
$(ducko_as_await_profile_loaded '"profile-change-photo-button"')
            set removeBtn to my findByAttr(profileWin, "AXIdentifier", "profile-remove-photo-button", 0, 30)
            if removeBtn is missing value then return "ERROR: Remove button not found (no avatar set?)"
            click removeBtn
            delay 2
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Avatar removed"
