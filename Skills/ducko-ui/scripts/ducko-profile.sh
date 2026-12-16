#!/bin/bash
# Open the account's My Profile window from the Contact menu, or bring it to the front when it is open already, and
# wait for it (profile-window|ACCOUNT_JID). With `retry`, then press its Try Again button, which shows after the
# profile could not be loaded.
# Usage: ducko-profile.sh ACCOUNT_JID [retry]
#   ACCOUNT_JID: the account whose profile to open, also when only one account is enabled. With more than one, My
#                Profile is a submenu with one item per account. Menu-bar items expose no identifier, so the script
#                presses the submenu item titled ACCOUNT_JID. An account with a display name is titled with that name
#                instead, so it can't be picked from the submenu. Either way it succeeds only once the window for
#                ACCOUNT_JID shows
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-profile.sh ACCOUNT_JID [retry]"
ACCOUNT="${1:-}"
ACTION="${2:-}"
if [[ -z "$ACCOUNT" ]] || (( $# > 2 )) || [[ -n "$ACTION" && "$ACTION" != retry ]]; then
    echo "$USAGE" >&2
    exit 1
fi

RESULT=$(osascript - "$ACCOUNT" "$ACTION" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set accountJid to item 1 of argv
    set profileAction to item 2 of argv
    tell application "System Events"
        if not (exists process "DuckoUITest") then return "ERROR: DuckoUITest is not running"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            -- My Profile is on the Contact menu (no shortcut): one item, or a submenu with one item per account.
            try
                set profileItem to (first menu item of menu 1 of menu bar item "Contact" of menu bar 1 whose name starts with "My Profile")
            on error
                return "ERROR: My Profile menu item not found"
            end try
            set targetItem to missing value
            if (count of menus of profileItem) > 0 then
                repeat with candidateItem in (menu items of menu 1 of profileItem)
                    set candidateName to missing value
                    try
                        set candidateName to name of candidateItem
                    end try
                    if my isExactly(candidateName, accountJid) then
                        set targetItem to contents of candidateItem
                        exit repeat
                    end if
                end repeat
                if targetItem is missing value then return "ERROR: no My Profile item for " & accountJid & " (an account with a display name shows that name, and menu-bar items expose no identifier to match the address)"
            else
                -- The one item opens the one enabled account, which the window check below confirms.
                set targetItem to profileItem
            end if
            if not (enabled of targetItem) then return "ERROR: the My Profile menu item is disabled"
            click targetItem
            -- Every My Profile window has the same title, so a reference by title can resolve to the window of another account.
            -- The loop raises the window by its index, which holds while the list is walked, then reads it back as the
            -- front window.
            set wantedWindowId to "profile-window|" & accountJid
            set windowDeadline to (current date) + 10
            set isRaised to false
            repeat
                repeat with candidateWin in windows
                    if (my countOf(wantedWindowId, my collectIdentifiers(candidateWin, "profile-window|", 0, 4))) > 0 then
                        perform action "AXRaise" of candidateWin
                        set isRaised to true
                        exit repeat
                    end if
                end repeat
                if isRaised then exit repeat
                if (current date) > windowDeadline then return "ERROR: the My Profile window for " & accountJid & " did not open"
                delay 0.3
            end repeat
            delay 0.3
$(ducko_as_require_profile_window)
            if profileAction is "retry" then
                set retryButton to my findByAttr(profileWin, "AXIdentifier", "profile-retry-button", 0, 30)
                if retryButton is missing value then return "ERROR: no Try Again button (the profile loaded, or is loading)"
                click retryButton
            end if
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

if [[ "$ACTION" == retry ]]; then
    ducko_check_result "$RESULT" "Pressed Try Again in the My Profile window for $ACCOUNT"
else
    ducko_check_result "$RESULT" "My Profile window open for $ACCOUNT"
fi
