#!/bin/bash
# Set one account's presence from its submenu in the menu-bar extra, leaving
# the other accounts alone. The submenus appear with 2+ enabled accounts and
# need "Show Ducko in menu bar" on (the default).
# Usage: ducko-account-status.sh ACCOUNT <available|away|xa|dnd|offline>
#   ACCOUNT: the account's label in the menu (its display name, else its JID). It matches the item named ACCOUNT,
#            else the one item containing it. Only account submenus match, never a status row such as Away.
#   offline disconnects just that account; any other status connects it if needed
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

usage() {
    echo "Usage: ducko-account-status.sh ACCOUNT <available|away|xa|dnd|offline>" >&2
    exit 1
}

[[ $# -eq 2 ]] || usage

LABEL=$(ducko_status_label "$2" 2> /dev/null) || usage

RESULT=$(osascript - "$1" "$LABEL" << APPLESCRIPT
$(ducko_as_handlers)

on run argv
    set accountLabel to item 1 of argv
    set statusLabel to item 2 of argv
    tell application "System Events"
        tell process "DuckoUITest"
            set extraItem to missing value
            try
                -- A call adds an item of its own to the menu bar.
                repeat with barItem in menu bar items of menu bar 2
                    if (my callItemLabel(contents of barItem)) is "" then
                        set extraItem to contents of barItem
                        exit repeat
                    end if
                end repeat
                click extraItem
                delay 0.3
                set extraMenu to menu 1 of extraItem
            on error
                return "ERROR: Menu-bar extra not found (is Show Ducko in menu bar on?)"
            end try
$(ducko_as_resolve_account_item extraMenu accountLabel "menu-bar menu" true)
            click accountItem
            delay 0.2
            try
                -- Match by prefix because the active row carries a trailing checkmark in its title.
                click (first menu item of menu 1 of accountItem whose name starts with statusLabel)
            on error
                key code 53
                return "ERROR: Status " & statusLabel & " not found in the submenu for " & accountLabel
            end try
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    ok) echo "Account status: $1 -> $2" ;;
    *)  echo "$RESULT" >&2; exit 1 ;;
esac
