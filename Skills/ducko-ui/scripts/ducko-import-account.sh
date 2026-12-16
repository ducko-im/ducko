#!/bin/bash
# Stage the Welcome window's Import tab, or the Import from Adium window, in the Lume VM: seed the account data and the
# chat log their discovery reads, set the account and chat-history switches, type passwords, and remove the seeded
# data afterwards. Runs only in the VM, even with DUCKO_UI_HOST=1, since it writes the current user's real data folders.
# Usage: ducko-import-account.sh seed ACCOUNT...
#        ducko-import-account.sh clean
#        ducko-import-account.sh [--window welcome|menu] fill ID PASSWORD
#        ducko-import-account.sh [--window welcome|menu] untick ID
#        ducko-import-account.sh [--window welcome|menu] history on|off
#        ducko-import-account.sh [--window welcome|menu] list
#   seed:    write the data for each ACCOUNT (UID, or UID,SERVER,PORT), with one chat log per account, and print the ID
#            each one got. Needs DUCKO_PROFILE set to a fresh profile, and refuses when that profile's folder or the
#            Adium 2.0 folder already exists, or the profile's defaults hold values. Launch the app with
#            ducko-launch.sh afterwards, since Welcome discovers only once
#   clean:   stop the app, remove the seeded folder and the profile folder, and empty the profile's defaults. Run it
#            only after a seed that succeeded
#   fill:    tick account ID and type PASSWORD into its password field
#   untick:  turn account ID off, so the import leaves it out
#   history: turn the "Chat history" switch on or off. It shows only when discovery found log files
#   list:    print each account's ID and switch, then the chat-history switch. An account already in Ducko ("Added"),
#            or one this import connected, is marked as one whose switch cannot be changed
#   --window: the window to act in: welcome (the default) or menu, the Import from Adium window
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm

USAGE="Usage: ducko-import-account.sh seed ACCOUNT... | clean | [--window welcome|menu] fill ID PASSWORD | [--window welcome|menu] untick ID | [--window welcome|menu] history on|off | [--window welcome|menu] list"
SCENE="welcome"
WINDOW_GIVEN=no
if [[ "${1:-}" == --window ]]; then
    case "${2:-}" in
        welcome) SCENE="welcome" ;;
        menu)    SCENE="import-adium" ;;
        *)       echo "$USAGE" >&2; exit 1 ;;
    esac
    WINDOW_GIVEN=yes
    shift 2
fi
ACTION="${1:-}"

# The volume is case-insensitive, so UITEST names the uitest profile's folder as well.
require_fresh_profile() {
    local profile="${DUCKO_PROFILE:-}"
    if [[ -z "$profile" || "$profile" == [uU][iI][tT][eE][sS][tT] || "$profile" == . || "$profile" == .. || ! "$profile" =~ ^[A-Za-z0-9._-]+$ ]]; then
        echo "ERROR: set DUCKO_PROFILE to a fresh profile name of its own (letters, digits, '.', '-' and '_'), not uitest" >&2
        exit 1
    fi
}

case "$ACTION" in
    seed)
        if (( $# < 2 )) || [[ "$WINDOW_GIVEN" == yes ]]; then echo "$USAGE" >&2; exit 1; fi
        require_fresh_profile
        shift
        swift "$SCRIPT_DIR/ducko-import-seed.swift" seed "$DUCKO_PROFILE" "$@"
        echo "Next: launch the app with DUCKO_PROFILE=$DUCKO_PROFILE ducko-launch.sh"
        exit 0
        ;;
    clean)
        if (( $# != 1 )) || [[ "$WINDOW_GIVEN" == yes ]]; then echo "$USAGE" >&2; exit 1; fi
        require_fresh_profile
        "$SCRIPT_DIR/ducko-stop.sh"
        swift "$SCRIPT_DIR/ducko-import-seed.swift" clean "$DUCKO_PROFILE"
        exit 0
        ;;
    fill)
        if (( $# != 3 )); then echo "$USAGE" >&2; exit 1; fi
        SUCCESS="Account $2 ticked and its password typed"
        ;;
    untick)
        if (( $# != 2 )); then echo "$USAGE" >&2; exit 1; fi
        SUCCESS="Account $2 unticked"
        ;;
    history)
        if (( $# != 2 )) || [[ "$2" != on && "$2" != off ]]; then echo "$USAGE" >&2; exit 1; fi
        SUCCESS="Chat history switched $2"
        ;;
    list)
        if (( $# != 1 )); then echo "$USAGE" >&2; exit 1; fi
        SUCCESS=""
        ;;
    *)
        echo "$USAGE" >&2
        exit 1
        ;;
esac

RESULT=$(osascript - "$ACTION" "${2:-}" "${3:-}" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set importAction to item 1 of argv
    set firstArg to item 2 of argv
    set secondArg to item 3 of argv
    tell application "System Events"
        if not (exists process "DuckoUITest") then return "ERROR: DuckoUITest is not running"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "$SCENE" "the $SCENE window not found" "win")
            if importAction is "list" then
                set listing to ""
                repeat with toggleId in (my collectIdentifiers(win, "account-toggle-", 0, 30))
                    set accountToggle to my findByAttr(win, "AXIdentifier", contents of toggleId, 0, 30)
                    if accountToggle is not missing value then
                        set accountId to my idSuffix("account-toggle-", contents of toggleId)
                        set lineText to accountId & " unticked"
                        if (value of accountToggle) is 1 then set lineText to accountId & " ticked"
                        if not (enabled of accountToggle) then set lineText to lineText & ", cannot be changed"
                        set listing to listing & lineText & linefeed
                    end if
                end repeat
                set historyToggle to my findByAttr(win, "AXIdentifier", "import-history-toggle", 0, 30)
                if historyToggle is missing value then
                    set listing to listing & "history: no log files found" & linefeed
                else if (value of historyToggle) is 1 then
                    set listing to listing & "history on" & linefeed
                else
                    set listing to listing & "history off" & linefeed
                end if
                return "LIST:" & listing
            end if
            if importAction is "history" then
                set historyToggle to my findByAttr(win, "AXIdentifier", "import-history-toggle", 0, 30)
                if historyToggle is missing value then return "ERROR: no chat history switch (discovery found no log files)"
                set wantedValue to 0
                if firstArg is "on" then set wantedValue to 1
                if (value of historyToggle) is not wantedValue then click historyToggle
                delay 0.3
                if (value of historyToggle) is not wantedValue then return "ERROR: the chat history switch did not change"
                return "ok"
            end if
            set accountToggle to my findByAttr(win, "AXIdentifier", "account-toggle-" & firstArg, 0, 30)
            if accountToggle is missing value then return "ERROR: no account " & firstArg & " in the Import list (seeded before the launch?)"
            if not (enabled of accountToggle) then return "ERROR: account " & firstArg & " cannot be changed: it is already in Ducko, or this import connected it"
            if importAction is "untick" then
                if (value of accountToggle) is 1 then click accountToggle
                delay 0.3
                if (value of accountToggle) is not 0 then return "ERROR: account " & firstArg & " is still ticked"
                return "ok"
            end if
            if (value of accountToggle) is 0 then click accountToggle
            set passwordId to "account-password-" & firstArg
            $(ducko_as_await_element 'passwordId' win window 5 'no password field for account " & firstArg & "' passwordField)
            $(ducko_as_fill_element "passwordField" "secondArg")
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    LIST:*) printf '%s\n' "${RESULT#LIST:}" ;;
    *)      ducko_check_result "$RESULT" "$SUCCESS" ;;
esac
