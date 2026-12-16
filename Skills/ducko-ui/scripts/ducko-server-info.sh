#!/bin/bash
# Read the Server contact row of an account's detail in Preferences > Accounts, or open or close the Server Info sheet
# its Details… opens. The row shows only while the account is connected.
# Usage: ducko-server-info.sh <show|details|close> [ACCOUNT_JID]
#   show:    print the row's text (the server's first contact address, None listed or Unavailable) and whether
#            Details… shows. It shows when the server lists more than one address.
#   details: press Details… and wait for the sheet to load (server-info-content)
#   close:   close the sheet with ducko-dismiss.swift, which targets DUCKO_PID when set, else the running DuckoUITest
#   ACCOUNT_JID: the account to read (default: the first account in the list); not for close
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-server-info.sh <show|details|close> [ACCOUNT_JID]"
ACTION="${1:-}"
ACCOUNT_JID="${2:-}"
case "$ACTION" in
    show|details) [[ $# -le 2 ]] || { echo "$USAGE" >&2; exit 1; } ;;
    close)
        [[ $# -eq 1 ]] || { echo "$USAGE" >&2; exit 1; }
        APP_PID=$(ducko_app_pid)
        exec swift "$SCRIPT_DIR/ducko-dismiss.swift" "$APP_PID" "server-info-view" "Done" ;;
    *) echo "$USAGE" >&2; exit 1 ;;
esac

"$SCRIPT_DIR/ducko-preferences.sh" > /dev/null
"$SCRIPT_DIR/ducko-preferences-tab.sh" Accounts > /dev/null
sleep 0.5

RESULT=$(osascript - "$ACTION" "$ACCOUNT_JID" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set infoAction to item 1 of argv
    set accountJid to item 2 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
$(ducko_as_select_account_row accountJid)
$(ducko_as_read_server_contact prefsWin contactText)
        if contactText is missing value then return "ERROR: the account detail shows no Server contact row; is the account connected?"
        set detailsButton to my findByAttr(prefsWin, "AXIdentifier", "account-server-details-button", 0, 30)
        if infoAction is "show" then
            set detailsShown to "absent"
            if detailsButton is not missing value then set detailsShown to "shown"
            return "REPORT:" & detailsShown
        end if
        if detailsButton is missing value then return "ERROR: the Server contact row shows no Details…; does the server list more than one address?"
        click detailsButton
$(ducko_as_await_element '"server-info-content"' prefsWin sheets 10 'the Server Info sheet did not finish loading' infoContent)
        return "ok"
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    REPORT:*)
        # System Events reads the row's link as "link", so take the row's text from the Swift AX read.
        CONTACT_TEXT=$(ducko_server_contact_text)
        printf 'Server contact: %s\nDetails…: %s\n' "$CONTACT_TEXT" "${RESULT#REPORT:}" ;;
    ok)       echo "Server Info sheet opened" ;;
    *)        echo "$RESULT" >&2; exit 1 ;;
esac
