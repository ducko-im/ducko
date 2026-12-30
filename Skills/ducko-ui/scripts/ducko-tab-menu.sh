#!/bin/bash
# Pick an item of a chat tab's context menu.
# Usage: ducko-tab-menu.sh <JID> <ITEM>
#   JID:   as for ducko-chat-tabs.sh
#   ITEM:  "Close Tab", "Move Tab Left", or "Move Tab Right". The menu leaves out a move past either end
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

if [[ $# -ne 2 ]]; then
    echo "Usage: ducko-tab-menu.sh <JID> <ITEM>" >&2
    exit 1
fi

JID="$1"
ITEM="$2"

case "$ITEM" in
    "Close Tab"|"Move Tab Left"|"Move Tab Right") ;;
    *) echo "ERROR: unknown item: $ITEM" >&2; exit 1 ;;
esac

RESULT=$(osascript - "$JID" << APPLESCRIPT
$(ducko_as_handlers)

on run argv
    set tabJID to item 1 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
            $(ducko_as_find_element_by_id '"chat-tab-bar"' 'chatWin' 'chat tab bar not found' 'tabBar')
            set tabChip to my findChatTab(tabBar, tabJID)
            if tabChip is missing value then return "ERROR: tab not found"
            $(ducko_as_click_context_menu_item "$ITEM" 'tabChip' 'chatWin')
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Picked $ITEM for $JID"
