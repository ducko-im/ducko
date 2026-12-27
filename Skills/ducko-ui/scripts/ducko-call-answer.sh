#!/bin/bash
# Accept or decline the call that rings here, in the panel at the top right of the screen. The panel takes no keyboard
# and shows over every app, so the script leaves the app in front where it is.
# Usage: ducko-call-answer.sh accept [--direct] | decline
#   accept:   press Accept, and wait until the call runs, which its item in the menu bar shows
#   --direct: also press Accept Anyway when Ducko asks whether someone outside the contact list may learn the IP
#             address. Without it the script fails and the question stays open, so run it again to agree or decline.
#   decline:  press Decline, or Cancel first while that question shows, and wait until the panel is gone
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

ACTION="${1:-}"
DIRECT=""
case "$ACTION:$#:${2:-}" in
    accept:1:)         SUCCESS="Accepted the call" ;;
    accept:2:--direct) SUCCESS="Accepted the call"; DIRECT="direct" ;;
    decline:1:)        SUCCESS="Declined the call" ;;
    *) echo "Usage: ducko-call-answer.sh accept [--direct] | decline" >&2; exit 1 ;;
esac

RESULT=$(osascript - "$ACTION" "$DIRECT" << APPLESCRIPT
$(ducko_as_handlers)

-- The text of the panel that tells what the call is, or why accepting it did not work.
on detailText(panelWin)
    set detail to my findByAttr(panelWin, "AXIdentifier", "incoming-call-detail", 0, 30)
    if detail is missing value then return ""
    tell application "System Events"
        try
            return (value of detail) as text
        end try
    end tell
    return ""
end detailText

on run argv
    set callAction to item 1 of argv
    set allowsDirect to (item 2 of argv) is "direct"
    tell application "System Events"
        tell process "DuckoUITest"
            $(ducko_as_await_content_window '"incoming-call"' '""' 5 "no call rings here" "several windows show an incoming call" 'panelWin' 'panelId')
            if callAction is "decline" then
                set cancelButton to my findByAttr(panelWin, "AXIdentifier", "incoming-call-direct-connection-cancel", 0, 30)
                if cancelButton is not missing value then
                    click cancelButton
                    delay 0.5
$(ducko_as_find_content_window '"incoming-call"' '""' 'panelWin' 'panelId')
                    if panelWin is missing value then return "ERROR: the call stopped ringing"
                end if
                $(ducko_as_click_element_by_id '"incoming-call-decline"' 'panelWin' "incoming-call-decline not found: no call rings in the panel")
                set panelDeadline to (current date) + 5
                repeat
                    delay 0.3
$(ducko_as_find_content_window '"incoming-call"' '""' 'panelWin' 'panelId')
                    if panelWin is missing value then return "ok"
                    if (current date) > panelDeadline then return "ERROR: the call still rings"
                end repeat
            end if

            set isAccepted to false
            set hasAgreed to false
            set ringingText to ""
            set emptyPasses to 0
            set acceptDeadline to (current date) + 40
            repeat
                -- The panel also closes while accepting is still under way, and the item reads Connecting… from then on, with
                -- what the user does after it, such as ", muted". The comma tells it from Reconnecting….
                set itemLabel to my runningCallLabel()
                if itemLabel is not "" and itemLabel does not contain ", Connecting…" then return "ok"
$(ducko_as_find_content_window '"incoming-call"' '""' 'panelWin' 'panelId')
                if panelWin is missing value then
                    if not isAccepted and not hasAgreed then return "ERROR: the call stopped ringing"
                    if itemLabel is "" then
                        set emptyPasses to emptyPasses + 1
                    else
                        set emptyPasses to 0
                    end if
                    if emptyPasses > 5 then return "ERROR: the call ended before it connected"
                else
                    set emptyPasses to 0
                    set agreeButton to my findByAttr(panelWin, "AXIdentifier", "incoming-call-direct-connection-confirm", 0, 30)
                    set acceptButton to my findByAttr(panelWin, "AXIdentifier", "incoming-call-accept", 0, 30)
                    if (my findByAttr(panelWin, "AXIdentifier", "incoming-call-microphone-dismiss", 0, 30)) is not missing value then
                        return "ERROR: Ducko may not use the microphone, so the call ended. Start the app with DUCKO_CALL_SYNTHETIC_MEDIA=1 to answer without one"
                    else if agreeButton is not missing value and not hasAgreed then
                        if not allowsDirect then return "ERROR: accepting would show the caller your IP address. Run with --direct to agree"
                        click agreeButton
                        set hasAgreed to true
                    else if acceptButton is not missing value and not isAccepted then
                        if enabled of acceptButton then
                            set ringingText to my detailText(panelWin)
                            click acceptButton
                            set isAccepted to true
                        end if
                    else if acceptButton is not missing value then
                        set problemText to my detailText(panelWin)
                        if problemText is not ringingText and problemText is not "" then return "ERROR: " & problemText
                    end if
                end if
                if (current date) > acceptDeadline then
                    if isAccepted or hasAgreed then return "ERROR: the accepted call did not connect within 40 seconds"
                    return "ERROR: incoming-call-accept stayed disabled (Ducko is reconnecting)"
                end if
                delay 0.5
            end repeat
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "$SUCCESS"
