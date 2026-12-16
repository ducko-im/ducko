#!/bin/bash
# Print the state of an account's detail in Preferences > Accounts: the texts of its Connection, Blocked contacts and
# Server contact rows, and whether Unregister Account…, Change Password… and Manage… are enabled. Opens Preferences on
# the Accounts tab and selects the account first. Waits for the Server contact row to finish loading. It never presses
# a button.
# Prints one line each, such as:
#   Connection: Encrypted · TLS 1.3
#   Blocked contacts: 0
#   Server contact: admin@example.com   (reads "not shown" while the account is not connected)
#   Unregister Account…: enabled
#   Change Password…: disabled          (reads "absent" for an account that signs in through a browser)
#   Manage…: enabled
# Usage: ducko-account-detail.sh [ACCOUNT_JID]
#   ACCOUNT_JID: the account to read (default: the first account in the list)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

if [[ $# -gt 1 ]]; then
    echo "Usage: ducko-account-detail.sh [ACCOUNT_JID]" >&2
    exit 1
fi

ACCOUNT_JID="${1:-}"

"$SCRIPT_DIR/ducko-preferences.sh" > /dev/null
"$SCRIPT_DIR/ducko-preferences-tab.sh" Accounts > /dev/null
sleep 0.5

RESULT=$(osascript - "$ACCOUNT_JID" << APPLESCRIPT
$(ducko_as_handlers)

-- Whether the button with the identifier is enabled, or absent.
on buttonState(win, buttonId)
    tell application "System Events"
        set detailButton to my findByAttr(win, "AXIdentifier", buttonId, 0, 30)
        if detailButton is missing value then return "absent"
        if enabled of detailButton then return "enabled"
        return "disabled"
    end tell
end buttonState

on run argv
    set accountJid to item 1 of argv
    set rowLabels to {"Connection", "Blocked contacts", "Server contact", "Advanced"}
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
$(ducko_as_select_account_row accountJid)
        set connectionText to my rowValue(prefsWin, "Connection", rowLabels)
        if connectionText is missing value then return "ERROR: the account detail shows no Connection row"
        set blockedText to my rowValue(prefsWin, "Blocked contacts", rowLabels)
        if blockedText is missing value then return "ERROR: the account detail shows no Blocked contacts row"
$(ducko_as_read_server_contact prefsWin contactText)
        if contactText is missing value then set contactText to "not shown"
        set report to "Connection: " & connectionText & linefeed
        set report to report & "Blocked contacts: " & blockedText & linefeed
        set report to report & "Server contact: " & contactText & linefeed
        set report to report & "Unregister Account…: " & my buttonState(prefsWin, "account-unregister-button") & linefeed
        set report to report & "Change Password…: " & my buttonState(prefsWin, "account-change-password-button") & linefeed
        set report to report & "Manage…: " & my buttonState(prefsWin, "account-blocked-manage-button") & linefeed
        return "REPORT:" & report
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    REPORT:*) REPORT="${RESULT#REPORT:}" ;;
    *)        echo "$RESULT" >&2; exit 1 ;;
esac

# System Events reads a shown Server contact row's link as "link", so take that row's text from the Swift AX read.
CONTACT_TEXT=""
if [[ $'\n'"$REPORT"$'\n' != *$'\n''Server contact: not shown'$'\n'* ]]; then
    CONTACT_TEXT=$(ducko_server_contact_text)
fi
while IFS= read -r line; do
    if [[ -n "$CONTACT_TEXT" && "$line" == "Server contact: "* ]]; then
        line="Server contact: $CONTACT_TEXT"
    fi
    printf '%s\n' "$line"
done <<< "$REPORT"
