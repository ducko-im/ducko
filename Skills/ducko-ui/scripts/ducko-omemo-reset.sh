#!/bin/bash
# Reset OMEMO encryption sessions from the Device Fingerprints sheet of the active chat.
# Usage: ducko-omemo-reset.sh <all|device> [DEVICE_ID]
#   all:                 open Device Fingerprints… from the chat header's encryption menu via ducko-encrypt.sh, so the
#                        sheet must be closed. Then press Reset All Sessions…, confirm Reset Sessions, and wait for the
#                        reset. It resets the sessions with the contact's devices and the account's other devices.
#                        Succeeds and closes the sheet with Done once the reset has run.
#                        Fails with the sheet's error (reset-all-sessions-error), leaving the sheet open, when a part
#                        failed. Also fails while the button is disabled: offline, or with no device to reset.
#                        A room's sheet has no Reset All Sessions….
#   device DEVICE_ID:    choose Reset Session in the device's pop-up in the Device Fingerprints sheet, which must
#                        already be open (via ducko-encrypt.sh fingerprints), and print what the reset did, from the
#                        device's status caption. The device may be one of the contact's or one of the account's other
#                        devices.
#
# A reset with the contact's devices adds a timeline note saying what it did. A reset of one of the account's other
# devices adds none.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-omemo-reset.sh <all|device> [DEVICE_ID]"
ACTION="${1:-}"
DEVICE_ID="${2:-}"

case "$ACTION" in
    all)
        if [[ -n "$DEVICE_ID" ]]; then echo "$USAGE" >&2; exit 1; fi ;;
    device)
        if [[ -z "$DEVICE_ID" ]]; then echo "Usage: ducko-omemo-reset.sh device DEVICE_ID" >&2; exit 1; fi ;;
    *)
        echo "$USAGE" >&2; exit 1 ;;
esac

if [[ "$ACTION" == all ]]; then
    "$SCRIPT_DIR/ducko-encrypt.sh" fingerprints > /dev/null
fi

# Done is disabled while a reset and the reload after it run, so the reset has finished once Done is enabled again. A
# reset can finish before its start is seen, so the wait for Done to turn disabled gives up after 3 seconds. Done can
# be missing from the tree for a moment, such as while the confirmation is still attached to the sheet, so only a
# chat window without a sheet means the sheet closed. Sets doneButton.
await_reset_finished() {
    cat << EOF
            set doneId to "device-fingerprints-done-button"
            set busyDeadline to (current date) + 3
            repeat
                set doneButton to my findByAttr(fingerprintSheet, "AXIdentifier", doneId, 0, 30)
                if doneButton is missing value then
                    if (count of sheets of chatWin) is 0 then return "ERROR: the Device Fingerprints sheet closed"
                else if not (enabled of doneButton) then
                    exit repeat
                end if
                if (current date) > busyDeadline then exit repeat
                delay 0.2
            end repeat
            set resetDeadline to (current date) + 60
            repeat
                set doneButton to my findByAttr(fingerprintSheet, "AXIdentifier", doneId, 0, 30)
                if doneButton is missing value then
                    if (count of sheets of chatWin) is 0 then return "ERROR: the Device Fingerprints sheet closed"
                else if enabled of doneButton then
                    exit repeat
                end if
                if (current date) > resetDeadline then return "ERROR: the reset did not finish"
                delay 0.5
            end repeat
EOF
}

RESULT=$(osascript - "$ACTION" "$DEVICE_ID" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set resetAction to item 1 of argv
    set deviceID to item 2 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            set sheetDeadline to (current date) + 5
            repeat while (count of sheets of chatWin) is 0
                if (current date) > sheetDeadline then return "ERROR: the Device Fingerprints sheet is not open"
                delay 0.3
            end repeat
            set fingerprintSheet to sheet 1 of chatWin
            if resetAction is "device" then
                set popUpId to "trust-popup-" & deviceID
                set statusId to "device-status-" & deviceID
                $(ducko_as_pick_popup_item 'popUpId' 'fingerprintSheet' '"Reset Session"')
                -- The reset replaces the caption of the last action, so the caption is its outcome only once it finished.
$(await_reset_finished)
                set statusText to my findByAttr(fingerprintSheet, "AXIdentifier", statusId, 0, 30)
                if statusText is missing value then return "ERROR: the reset of device " & deviceID & " reported nothing"
                return "REPORT:" & (value of statusText)
            end if

            $(ducko_as_await_element '"reset-all-sessions-button"' fingerprintSheet window 10 'Reset All Sessions… not found (a room has none)' resetAllButton)
            if not (enabled of resetAllButton) then return "ERROR: Reset All Sessions… is disabled: it needs a connected account and a device besides this Mac"
            click resetAllButton
            -- The confirmation can attach to the sheet or to the chat window.
            set confirmButton to missing value
            set confirmDeadline to (current date) + 5
            repeat while confirmButton is missing value
                delay 0.3
                repeat with dialogSheet in ((sheets of fingerprintSheet) & (sheets of chatWin))
                    set confirmButton to my findButtonByLabel(dialogSheet, "Reset Sessions", 0, 10)
                    if confirmButton is not missing value then exit repeat
                end repeat
                if confirmButton is missing value and (current date) > confirmDeadline then return "ERROR: the Reset Sessions confirmation did not appear"
            end repeat
            click confirmButton
$(await_reset_finished)
            set resetError to my findByAttr(fingerprintSheet, "AXIdentifier", "reset-all-sessions-error", 0, 30)
            if resetError is not missing value then return "ERROR: " & (value of resetError)
            click doneButton
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

case "$ACTION" in
    all)
        ducko_check_result "$RESULT" "Reset the encryption sessions with the contact's devices and the account's other devices" ;;
    device)
        case "$RESULT" in
            REPORT:*) echo "Reset the session with device $DEVICE_ID: ${RESULT#REPORT:}" ;;
            *)        echo "$RESULT" >&2; exit 1 ;;
        esac ;;
esac
