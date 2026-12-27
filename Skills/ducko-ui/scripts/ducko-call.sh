#!/bin/bash
# Press Call in the active chat's header and wait until the call is placed, which its row in the chat shows with a
# hang-up button. The header offers no call while the account is offline, or when none of the contact's devices takes
# calls.
# Usage: ducko-call.sh [--direct]
#   --direct: press Call Anyway when Ducko asks whether someone outside the contact list may learn the IP address.
#             Without it the question is cancelled and the script fails.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

case "$#:${1:-}" in
    0:)         DIRECT="" ;;
    1:--direct) DIRECT="direct" ;;
    *) echo "Usage: ducko-call.sh [--direct]" >&2; exit 1 ;;
esac

RESULT=$(osascript - "$DIRECT" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set allowsDirect to (item 1 of argv) is "direct"
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            $(ducko_as_find_element_by_id '"call-button"' 'chatWin' "call-button not found: the account is offline, or no device of the contact takes calls" 'callButton')
            if not (enabled of callButton) then return "ERROR: call-button is disabled (another call rings, runs or is being placed, or Ducko reconnects)"
            -- System Events reads no label on the button. Enabled, it is about a call with this contact when there is one.
            if (my findByAttr(chatWin, "AXIdentifier", "call-hang-up", 0, 30)) is not missing value then return "ERROR: a call with this contact is under way"
$(ducko_as_find_content_window '"incoming-call"' '""' 'panelWin' 'panelId')
            if panelWin is not missing value then return "ERROR: this contact is calling, so use ducko-call-answer.sh"
            click callButton
            set hasAgreed to false
            set callDeadline to (current date) + 20
            repeat
                delay 0.5
$(ducko_as_find_scene_window "chat" "chatWin")
                if chatWin is not missing value then
                    if (my findByAttr(chatWin, "AXIdentifier", "call-hang-up", 0, 30)) is not missing value then return "ok"
                    if (count of sheets of chatWin) > 0 and not hasAgreed then
                        set question to sheet 1 of chatWin
                        set agreeButton to my findButtonByLabel(question, "Call Anyway", 0, 30)
                        if agreeButton is not missing value then
                            if allowsDirect then
                                click agreeButton
                                set hasAgreed to true
                            else
                                $(ducko_as_click_button_by_label "Cancel" 'question')
                                return "ERROR: the call would show the contact your IP address. Run with --direct to agree"
                            end if
                        else if (my findButtonByLabel(question, "Open System Settings", 0, 30)) is not missing value then
                            $(ducko_as_click_button_by_label "OK" 'question')
                            return "ERROR: Ducko may not use the microphone. Start the app with DUCKO_CALL_SYNTHETIC_MEDIA=1 to call without one"
                        end if
                    end if
                end if
                if (current date) > callDeadline then return "ERROR: the call was not placed within 20 seconds (the banner over the message field may say why)"
            end repeat
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Calling"
