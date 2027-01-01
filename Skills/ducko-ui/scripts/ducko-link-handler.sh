#!/bin/bash
# Read or change the "Default XMPP app" pop-up in Preferences > General, which names the app macOS opens xmpp: links
# with, or stage another app for it. The setting belongs to the logged-in user, not to the profile, so the script runs
# only in the VM, even with DUCKO_UI_HOST=1.
# Usage: ducko-link-handler.sh [show|use|stage-other|clean]
#   show:        print the app the pop-up shows (the default)
#   use:         choose the DuckoUITest copy in the pop-up, and print the row as show does. Fails when the pop-up goes back
#                to another app within a second, as when macOS refuses the change
#   stage-other: build and register a small stand-in app for xmpp: links and make it the default, since the row shows
#                only while another app can open them too. It stays open once it got a link, so a running stand-in shows
#                that one reached it
#   clean:       quit and remove the stand-in
# show and use print one line, such as "Default XMPP app: DuckoLinkStandIn". Without the row, as in a build that doesn't
# declare the scheme, show prints "Default XMPP app: no row" and use fails.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm

ACTION="${1:-show}"
if (( $# > 1 )); then ACTION=""; fi
case "$ACTION" in
    show|use) ;;
    stage-other|clean)
        exec swift "$SCRIPT_DIR/ducko-link-handler.swift" "$ACTION" "$(dirname "$(ducko_copy_path)")"
        ;;
    *)
        echo "Usage: ducko-link-handler.sh [show|use|stage-other|clean]" >&2
        exit 1
        ;;
esac

"$SCRIPT_DIR/ducko-preferences.sh" > /dev/null
"$SCRIPT_DIR/ducko-preferences-tab.sh" General > /dev/null

RESULT=$(osascript - "$ACTION" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set linkAction to item 1 of argv
    tell application "System Events"
        -- The app reads the row again only when Settings becomes active, so a window already in front can be out of date.
        set frontmost of process "Finder" to true
        delay 0.5
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "$DUCKO_SETTINGS_SCENE" "Preferences window not found" "prefsWin")
            set appPicker to my findByAttr(prefsWin, "AXIdentifier", "default-xmpp-app-picker", 0, 30)
            if appPicker is missing value then
                if linkAction is "show" then return "REPORT:Default XMPP app: no row"
                return "ERROR: no Default XMPP app row, since no other app opens xmpp: links or this build does not declare the scheme"
            end if
            if linkAction is "use" then
                click appPicker
                delay 0.5
                click (first menu item of menu 1 of appPicker whose title is "DuckoUITest")
                set changeDeadline to (current date) + 10
                repeat until (value of appPicker as text) is "DuckoUITest"
                    if (current date) > changeDeadline then return "ERROR: the pop-up still shows " & (value of appPicker as text) & " after 10 seconds"
                    delay 0.3
                end repeat
                -- The app shows the choice at once, and goes back to the old one when macOS refuses it.
                delay 1
            end if
            return "REPORT:Default XMPP app: " & (value of appPicker as text)
        end tell
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    REPORT:*) ROW="${RESULT#REPORT:}" ;;
    *)        echo "$RESULT" >&2; exit 1 ;;
esac
if [[ "$ACTION" == use && "$ROW" != "Default XMPP app: DuckoUITest" ]]; then
    echo "ERROR: macOS did not take the choice; the row shows \"$ROW\" again" >&2
    exit 1
fi
printf '%s\n' "$ROW"
