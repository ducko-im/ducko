#!/bin/bash
# Edit fields of the account's My Profile window and optionally save.
# Opens the window first with ducko-profile.sh, and waits for the profile to load, since Save and the fields stay
# disabled until it has. An empty value clears its field.
#
# Fields under More Details are reachable only once it is expanded, so the script expands it when an option needs one.
#
# --add-email presses Add Email there, leaving a blank entry, which Save leaves out.
#
# With --save, succeeds once the window has closed, and fails with the window's error when it shows one.
#
# More Details' disclosure triangle takes no accessibility action, and System Events reads no label on Add Email, so
# ducko-profile-details.swift opens the group with a click posted on its chevron and presses Add Email through Swift AX.
# The rest walks the window via findByAttr rather than `entire contents`, which collapses on the nested profile form on
# macOS 26.
# Usage: ducko-edit-profile.sh ACCOUNT_JID [--fullname NAME] [--nickname NICK] [--email EMAIL] [--phone PHONE]
#                              [--given NAME] [--family NAME] [--org ORG] [--title TITLE] [--add-email] [--save]
set -euo pipefail

SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPTS/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-edit-profile.sh ACCOUNT_JID [--fullname NAME] [--nickname NICK] [--email EMAIL] [--phone PHONE] [--given NAME] [--family NAME] [--org ORG] [--title TITLE] [--add-email] [--save]"
ACCOUNT="${1:-}"
if [[ -z "$ACCOUNT" || "$ACCOUNT" == --* ]]; then
    echo "$USAGE" >&2
    exit 1
fi
shift

SAVE="no"
ADD_EMAIL="no"
NEEDS_MORE_DETAILS="no"
FIELDS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --fullname | --nickname | --email | --phone | --given | --family | --org | --title)
            if [[ $# -lt 2 ]]; then echo "$USAGE" >&2; exit 1; fi
            case "$1" in
                --fullname) FIELDS+=("profile-fullname-field" "$2") ;;
                --nickname) FIELDS+=("profile-nickname-field" "$2") ;;
                --email)    FIELDS+=("profile-email-field-0" "$2") ;;
                --phone)    FIELDS+=("profile-phone-field-0" "$2") ;;
                --given)    FIELDS+=("profile-given-name-field" "$2"); NEEDS_MORE_DETAILS="yes" ;;
                --family)   FIELDS+=("profile-family-name-field" "$2"); NEEDS_MORE_DETAILS="yes" ;;
                --org)      FIELDS+=("profile-org-field" "$2"); NEEDS_MORE_DETAILS="yes" ;;
                --title)    FIELDS+=("profile-title-field" "$2"); NEEDS_MORE_DETAILS="yes" ;;
            esac
            shift 2
            ;;
        --add-email) ADD_EMAIL="yes"; NEEDS_MORE_DETAILS="yes"; shift ;;
        --save)      SAVE="yes"; shift ;;
        *)
            echo "$USAGE" >&2
            exit 1
            ;;
    esac
done

"$SCRIPTS/ducko-profile.sh" "$ACCOUNT" > /dev/null

RESULT=$(osascript - "$ACCOUNT" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set accountJid to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
            -- ducko-profile.sh left the window for the account in front.
$(ducko_as_require_profile_window)
$(ducko_as_await_profile_loaded '"profile-save-button"')
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)
if [[ "$RESULT" != ok ]]; then
    echo "$RESULT" >&2
    exit 1
fi

if [[ "$NEEDS_MORE_DETAILS" == yes ]]; then
    APP_PID=$(ducko_app_pid)
    swift "$SCRIPTS/ducko-profile-details.swift" "$APP_PID" "$ACCOUNT" expand > /dev/null
fi

RESULT=$(osascript - "$ACCOUNT" ${FIELDS[@]+"${FIELDS[@]}"} << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set accountJid to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
$(ducko_as_require_profile_window)
            repeat with argIndex from 2 to (count of argv) by 2
                set fieldId to item argIndex of argv
                set fieldValue to item (argIndex + 1) of argv
                $(ducko_as_fill_field_by_id 'fieldId' 'profileWin' 'fieldValue' '" & fieldId & " not found')
            end repeat
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)
if [[ "$RESULT" != ok ]]; then
    echo "$RESULT" >&2
    exit 1
fi

# After the fields, so --email fills the first entry before the blank one is added.
if [[ "$ADD_EMAIL" == yes ]]; then
    swift "$SCRIPTS/ducko-profile-details.swift" "$APP_PID" "$ACCOUNT" add-email > /dev/null
fi

if [[ "$SAVE" == yes ]]; then
    RESULT=$(osascript - "$ACCOUNT" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set accountJid to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
$(ducko_as_require_profile_window)
            $(ducko_as_click_element_by_id '"profile-save-button"' 'profileWin' 'profile-save-button not found')
            $(ducko_as_await_window_closed '"profile-window|"' '"profile-error"' 15 "the My Profile window stayed open" content accountJid)
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)
fi

ducko_check_result "$RESULT" "Profile updated"
