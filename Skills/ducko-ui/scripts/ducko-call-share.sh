#!/bin/bash
# Share the screen, or stop sharing it, from the running call's row in the active chat.
# Usage: ducko-call-share.sh on [--replace-camera] | off
#   on:  press Share Screen and wait until the call's item in the menu bar says that something is shared. An app started
#        with DUCKO_CALL_SYNTHETIC_MEDIA=1 shares a drawn display at once. Otherwise macOS asks what to share, and somebody
#        has to choose it within 20 seconds.
#   off: press Stop Sharing
#   --replace-camera: agree when Ducko asks whether the screen may take the place of the camera, which it does when the other
#                     app shows one video at a time. Without it the question is cancelled and the script fails.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

case "$#:${1:-}:${2:-}" in
    1:on:)                 ACTION="on";  REPLACE="";        SUCCESS="Sharing the screen" ;;
    2:on:--replace-camera) ACTION="on";  REPLACE="replace"; SUCCESS="Sharing the screen" ;;
    1:off:)                ACTION="off"; REPLACE="";        SUCCESS="Stopped sharing" ;;
    *) echo "Usage: ducko-call-share.sh on [--replace-camera] | off" >&2; exit 1 ;;
esac

RESULT=$(osascript - "$ACTION" "$REPLACE" << APPLESCRIPT
$(ducko_as_handlers)

-- System Events reads no label on the share button, while the item of the call in the menu bar says what is shared.
on isSharing()
    return (my runningCallLabel()) contains ", sharing "
end isSharing

on run argv
    set wantsSharing to (item 1 of argv) is "on"
    set mayReplaceCamera to (item 2 of argv) is "replace"
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            $(ducko_as_find_element_by_id '"call-share"' 'chatWin' "call-share not found: no call runs in this chat" 'shareButton')
            if (my isSharing()) is wantsSharing then return "ERROR: sharing is " & (item 1 of argv) & " already"
            if not (enabled of shareButton) then return "ERROR: call-share is disabled (the call does not run yet, or its tooltip says why)"
            click shareButton
            set shareDeadline to (current date) + 20
            repeat
                delay 0.3
                if (my isSharing()) is wantsSharing then return "ok"
                set confirmButton to my findByAttr(chatWin, "AXIdentifier", "call-share-confirm", 0, 30)
                if confirmButton is not missing value then
                    if not mayReplaceCamera then
                        $(ducko_as_click_element_by_id '"call-share-cancel"' 'chatWin' "call-share-cancel not found")
                        return "ERROR: the screen would replace the camera. Run with --replace-camera to agree"
                    end if
                    click confirmButton
                    set mayReplaceCamera to false
                    delay 1
                end if
                if (current date) > shareDeadline then return "ERROR: sharing is not " & (item 1 of argv) & " after 20 seconds (nobody chose what to share, or the notice under call-share says why)"
            end repeat
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "$SUCCESS"
