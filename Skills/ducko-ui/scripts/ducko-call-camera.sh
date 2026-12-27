#!/bin/bash
# Turn the camera on or off, switch it, or bring back the video window, from the running call's row in the active chat.
# Usage: ducko-call-camera.sh on [CAMERA] | off | choose CAMERA | show
#   on:     open the camera's preview, pick CAMERA in it when given, and press Turn On Camera once the picture runs
#   off:    turn the camera off
#   choose: switch the camera that is on to CAMERA
#   show:   press Show Video, which brings the video window to the front or back, and wait for that window
#   CAMERA: an item of the camera menu, such as "System Default" or "Synthetic Phone"
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

ACTION="${1:-}"
CAMERA="${2:-}"
case "$ACTION:$#" in
    on:1|on:2) SUCCESS="Turned the camera on" ;;
    off:1)     SUCCESS="Turned the camera off" ;;
    choose:2)  SUCCESS="Switched the camera" ;;
    show:1)    SUCCESS="Showed the video window" ;;
    *) echo "Usage: ducko-call-camera.sh on [CAMERA] | off | choose CAMERA | show" >&2; exit 1 ;;
esac

RESULT=$(osascript - "$ACTION" "$CAMERA" << APPLESCRIPT
$(ducko_as_handlers)

-- System Events reads no label on the camera button. The control beside it is a menu only while the camera is on.
on cameraIsOn(chatWin)
    set chooser to my findByAttr(chatWin, "AXIdentifier", "call-camera-devices", 0, 30)
    if chooser is missing value then return false
    tell application "System Events" to return (role of chooser) is "AXMenuButton"
end cameraIsOn

on run argv
    set cameraAction to item 1 of argv
    set cameraName to item 2 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            if cameraAction is "show" then
                $(ducko_as_click_element_by_id '"call-show-video"' 'chatWin' "call-show-video not found: the contact shows nothing")
                $(ducko_as_await_scene_window "call-video" 5 "the video window did not open" "videoWin")
                return "ok"
            end if
            $(ducko_as_find_element_by_id '"call-camera"' 'chatWin' "call-camera not found: no call runs in this chat" 'cameraButton')
            set isOn to my cameraIsOn(chatWin)
            if cameraAction is "choose" then
                if not isOn then return "ERROR: the camera is off, so choose one with: on CAMERA"
                $(ducko_as_pick_popup_item '"call-camera-devices"' 'chatWin' 'cameraName')
                return "ok"
            end if
            if isOn is (cameraAction is "on") then return "ERROR: the camera is " & cameraAction & " already"
            if not (enabled of cameraButton) then return "ERROR: call-camera is disabled (the call does not run yet, or its tooltip says why)"
            click cameraButton
            if cameraAction is "on" then
                $(ducko_as_await_element '"camera-preview-cancel"' 'chatWin' window 15 "the preview did not open" 'cancelButton')
                if (my findByAttr(chatWin, "AXIdentifier", "camera-preview-settings", 0, 30)) is not missing value then
                    click cancelButton
                    return "ERROR: Ducko may not use the camera. Start the app with DUCKO_CALL_SYNTHETIC_MEDIA=1 to show one without"
                end if
                if cameraName is not "" then
                    delay 1
                    $(ducko_as_pick_popup_item '"camera-preview-devices"' 'chatWin' 'cameraName' "camera")
                    -- The choice disables the button until the chosen camera runs, which takes a moment to show.
                    delay 1
                end if
                set pictureDeadline to (current date) + 15
                repeat
                    $(ducko_as_find_element_by_id '"camera-preview-confirm"' 'chatWin' "the preview closed" 'confirmButton')
                    if enabled of confirmButton then exit repeat
                    if (current date) > pictureDeadline then return "ERROR: the camera shows no picture"
                    delay 0.3
                end repeat
                click confirmButton
            end if
            set buttonDeadline to (current date) + 5
            repeat
                delay 0.3
                $(ducko_as_find_element_by_id '"call-camera"' 'chatWin' "the call ended" 'cameraButton')
                if (my cameraIsOn(chatWin)) is (cameraAction is "on") then return "ok"
                if (current date) > buttonDeadline then return "ERROR: the camera button did not change"
            end repeat
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "$SUCCESS"
