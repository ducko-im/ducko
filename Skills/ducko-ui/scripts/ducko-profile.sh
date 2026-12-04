#!/bin/bash
# Open the My Profile sheet from the Contact menu, raising Contacts first, since the sheet opens on it.
# Succeeds once the sheet shows, or at once when it is already open (for ACCOUNT, when one is given).
# Usage: ducko-profile.sh [ACCOUNT]
#   ACCOUNT: with more than one account enabled, My Profile is a submenu with one item per account. The script picks the
#            item named ACCOUNT, else the one item containing it, or the first item without ACCOUNT. Given ACCOUNT, an
#            open sheet counts only when it names that item's account. With one account enabled there is no submenu,
#            and passing ACCOUNT fails
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

ACCOUNT="${1:-}"

RESULT=$(osascript - "$ACCOUNT" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set acct to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "contacts" "Contacts window not found" "contactWin")
            -- My Profile is on the Contact menu (no shortcut). Its submenu also resolves ACCOUNT for an open sheet.
            try
                set profileItem to (first menu item of menu 1 of menu bar item "Contact" of menu bar 1 whose name starts with "My Profile")
            on error
                return "ERROR: My Profile menu item not found"
            end try
            set hasAccountMenu to (count of menus of profileItem) > 0
            set wantedAccount to ""
            if acct is not "" then
                if not hasAccountMenu then return "ERROR: My Profile has no account submenu (only one account is enabled)"
                set accountItem to my accountMenuItem(menu 1 of profileItem, acct)
                if class of accountItem is text then
                    if accountItem = "none" then return "ERROR: account not in the My Profile menu: " & acct
                    return "ERROR: several My Profile accounts match " & acct & "; pass a label only one account shows"
                end if
                set wantedAccount to name of accountItem
            end if
            if (my findInSheets(contactWin, "profile-edit-view")) is not missing value then
                if wantedAccount is "" then return "ok"
                -- The sheet names its account once the profile has loaded, which can take as long as the vCard request.
                $(ducko_as_await_element '"profile-account-label"' contactWin sheets 30 'the open profile sheet names no account' accountLabel)
                set openAccount to value of accountLabel
                considering case
                    if openAccount is wantedAccount then return "ok"
                end considering
                return "ERROR: the open profile sheet is for " & openAccount & "; close it first"
            end if
            if not (enabled of profileItem) then return "ERROR: My Profile menu item is disabled"
            if hasAccountMenu then
                if acct is "" then
                    set profileItem to first menu item of menu 1 of profileItem
                else
                    set profileItem to accountItem
                end if
            end if
            click profileItem
            $(ducko_as_await_element '"profile-edit-view"' contactWin sheets 5 'Profile sheet did not open' profileView)
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Profile sheet opened${ACCOUNT:+ for $ACCOUNT}"
