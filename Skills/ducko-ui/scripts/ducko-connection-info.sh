#!/bin/bash
# Open the Connection Info sheet with Details… in an account's Connection row in Preferences > Accounts, and wait for
# the sheet. Details… shows only while the account is connected over TLS.
# Uses script composition to ensure the Accounts tab is active first.
# Usage: ducko-connection-info.sh [open [ACCOUNT_JID]|close]
#   ACCOUNT_JID: the account whose sheet to open (default: the first account in the list)
# Closing targets DUCKO_PID when set, else the single running DuckoUITest.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-connection-info.sh [open [ACCOUNT_JID]|close]"
case "${1:-open}" in
    open)
        if [[ $# -gt 2 ]]; then echo "$USAGE" >&2; exit 1; fi ;;
    close)
        if [[ $# -gt 1 ]]; then echo "$USAGE" >&2; exit 1; fi
        APP_PID=$(ducko_app_pid)
        exec swift "$SCRIPT_DIR/ducko-dismiss.swift" "$APP_PID" "connection-info-view" "Done" ;;
    *) echo "$USAGE" >&2; exit 1 ;;
esac
ACCOUNT_JID="${2:-}"

# Ensure Preferences window is open on the Accounts tab
"$SCRIPT_DIR/ducko-preferences.sh" > /dev/null
"$SCRIPT_DIR/ducko-preferences-tab.sh" Accounts > /dev/null

RESULT=$(osascript - "$ACCOUNT_JID" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set accountJid to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
$(ducko_as_click_account_control '"account-connection-details-button"' accountJid "Details… in the Connection row")
$(ducko_as_await_element '"connection-info-view"' prefsWin sheets 5 'the Connection Info sheet did not open' infoView)
        return "ok"
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Connection Info sheet opened"
