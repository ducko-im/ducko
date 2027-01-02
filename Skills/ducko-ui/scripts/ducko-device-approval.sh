#!/bin/bash
# Decide which devices may read the active chat's messages, in the bar above the message field: the one that asks while a
# message waits (device-approval-bar), or a room's notice about who was left out (left-out-members-bar), whose review it
# opens when the device has no row yet.
# Succeeds once the device's row shows the decision, or is gone with the bar. After the last decision, the app sends what
# waited by itself.
# When a decision could not be stored, it fails with the reason the row shows (device-problem-JID-DEVICE_ID).
# Usage: ducko-device-approval.sh <trust|refuse> JID DEVICE_ID
#        ducko-device-approval.sh trust-all
#   JID:        the device's owner: the contact, a room's member, or the account itself
#   DEVICE_ID:  the numeric device ID
#   trust-all:  trust every device that is still undecided. Only device-approval-bar offers it, with two rows or more.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

usage() {
    echo "Usage: ducko-device-approval.sh <trust|refuse> JID DEVICE_ID" >&2
    echo "       ducko-device-approval.sh trust-all" >&2
    exit 1
}

ACTION="${1:-}"
case "$ACTION" in
    trust | refuse)
        if [[ $# -ne 3 || -z "$2" || -z "$3" ]]; then usage; fi
        BUTTON_ID="$ACTION-device-$2-$3"
        PROBLEM_ID="device-problem-$2-$3"
        NOT_FOUND="no bar above the message field lists the device"
        SUCCESS="Device $3 of $2: $ACTION" ;;
    trust-all)
        if [[ $# -ne 1 ]]; then usage; fi
        BUTTON_ID="trust-all-devices-button"
        PROBLEM_ID=""
        NOT_FOUND="trust-all-devices-button not found: nothing waits for a decision, or only one device does"
        SUCCESS="Trusted all undecided devices" ;;
    *) usage ;;
esac

RESULT=$(osascript - "$BUTTON_ID" "$PROBLEM_ID" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set buttonId to item 1 of argv
    set problemId to item 2 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            if problemId is not "" and (my findByAttr(chatWin, "AXIdentifier", buttonId, 0, 30)) is missing value then
                -- The review reads the keys of the devices before it shows their rows.
                set reviewButton to my findByAttr(chatWin, "AXIdentifier", "review-left-out-devices-button", 0, 30)
                if reviewButton is not missing value then click reviewButton
            end if
            $(ducko_as_await_element buttonId chatWin window 10 "$NOT_FOUND" decisionButton '"chat"')
            click decisionButton

            -- The chosen button of a row carries AXSelected, and trust-all-devices-button goes once every device is decided.
            set decisionDeadline to (current date) + 15
            repeat
                delay 0.5
                $(ducko_as_find_scene_window "chat" "chatWin")
                if chatWin is missing value then return "ERROR: the chat window closed"
                set decisionButton to my findByAttr(chatWin, "AXIdentifier", buttonId, 0, 30)
                if decisionButton is missing value then return "ok"
                try
                    if (value of attribute "AXSelected" of decisionButton) is true then return "ok"
                end try
                if (current date) > decisionDeadline then exit repeat
            end repeat
            set problemIds to {problemId}
            if problemId is "" then set problemIds to my collectIdentifiers(chatWin, "device-problem-", 0, 30)
            repeat with shownId in problemIds
                set problemText to my findByAttr(chatWin, "AXIdentifier", contents of shownId, 0, 30)
                if problemText is not missing value then return "ERROR: " & (value of problemText)
            end repeat
            return "ERROR: the decision does not show"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "$SUCCESS"
