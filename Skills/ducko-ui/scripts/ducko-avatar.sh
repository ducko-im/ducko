#!/bin/bash
# Upload an avatar image through the account's My Profile window.
# Opens the window with ducko-profile.sh, waits for the profile to load, clicks "Change Photo…",
# fills the file importer through ducko-file-panel.swift, and checks that it closed.
# Usage: ducko-avatar.sh ACCOUNT_JID IMAGE_PATH
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

ACCOUNT="${1:?Usage: ducko-avatar.sh ACCOUNT_JID IMAGE_PATH}"
IMAGE_PATH="${2:?Usage: ducko-avatar.sh ACCOUNT_JID IMAGE_PATH}"

# Resolve to absolute path
if [[ "$IMAGE_PATH" != /* ]]; then
    IMAGE_PATH="$(cd "$(dirname "$IMAGE_PATH")" && pwd)/${IMAGE_PATH##*/}"
fi

if [[ ! -f "$IMAGE_PATH" ]]; then
    echo "ERROR: File not found: $IMAGE_PATH" >&2
    exit 1
fi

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
            -- Change Photo stays disabled until the profile has loaded.
$(ducko_as_await_profile_loaded '"profile-change-photo-button"')
            click loadedButton
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_fill_open_panel "$RESULT" "$IMAGE_PATH"
echo "Avatar uploaded"
