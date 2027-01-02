#!/bin/bash
# Set an OMEMO device's trust from its pop-up (trust-popup-DEVICE_ID) in the Device Fingerprints sheet.
# Open the sheet first with ducko-encrypt.sh fingerprints.
# Succeeds once the pop-up shows the chosen trust. An undecided device shows Not Decided, or Trusted on
# First Use with that setting on, until a trust is chosen.
# When the change did not take, such as a Verified for a fingerprint that no longer matches the key, it fails with the
# device's status caption (device-status-DEVICE_ID), or else with the trust the pop-up shows.
# Verified and Trusted cannot be chosen while the device has no fingerprint.
#
# Walks the sheet via findByAttr rather than `entire contents`, which collapses on the nested device list on macOS 26.
# Usage: ducko-device-trust.sh DEVICE_ID TRUST
#   DEVICE_ID: the numeric device ID
#   TRUST:     Verified, Trusted or Not Trusted
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-device-trust.sh DEVICE_ID <Verified|Trusted|Not Trusted>"
if [[ $# -ne 2 ]]; then
    echo "$USAGE" >&2
    exit 1
fi

DEVICE_ID="$1"
TRUST="$2"
case "$TRUST" in
    Verified | Trusted | "Not Trusted") ;;
    *) echo "$USAGE" >&2; exit 1 ;;
esac

RESULT=$(osascript - "$DEVICE_ID" "$TRUST" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set deviceID to item 1 of argv
    set wantedTrust to item 2 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            -- The pop-up opens its menu only in the key window.
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            if (count of sheets of chatWin) is 0 then return "ERROR: the Device Fingerprints sheet is not open"
            set fingerprintSheet to sheet 1 of chatWin
            set popUpId to "trust-popup-" & deviceID
            $(ducko_as_pick_popup_item 'popUpId' 'fingerprintSheet' 'wantedTrust')
            -- The pop-up is disabled while the change and the reload after it run, then shows the stored trust.
            set trustDeadline to (current date) + 15
            repeat
                set trustPopUp to my findByAttr(fingerprintSheet, "AXIdentifier", popUpId, 0, 30)
                if trustPopUp is not missing value then
                    if (enabled of trustPopUp) and (my isExactly(value of trustPopUp, wantedTrust)) then return "ok"
                end if
                if (current date) > trustDeadline then exit repeat
                delay 0.5
            end repeat
            set statusText to my findByAttr(fingerprintSheet, "AXIdentifier", "device-status-" & deviceID, 0, 30)
            if statusText is not missing value then return "ERROR: " & (value of statusText)
            set shownTrust to "nothing"
            try
                set shownTrust to (value of trustPopUp) as text
            end try
            return "ERROR: the pop-up of device " & deviceID & " shows " & shownTrust & ", not " & wantedTrust
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Device $DEVICE_ID: $TRUST"
