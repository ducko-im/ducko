#!/bin/bash
# Enumerate, select, cycle, move, or close the bottom conversation tabs in the chat window.
# Usage: ducko-chat-tabs.sh <list|select|close|next|previous|move-left|move-right|close-all> [JID]
#   list:        print the identity of all open tabs in order, those scrolled out of view included (one per line)
#   select JID:  raise the chat window and click the tab for JID to make it active
#   close JID:   close the tab through its "Close Tab" accessibility action
#   next:        Window > Select Next Tab (⌃⇥), wrapping at the end
#   previous:    Window > Select Previous Tab (⌃⇧⇥), wrapping at the start
#   move-left [JID], move-right [JID]:
#                move the tab for JID one place through its "Move Tab Left" or "Move Tab Right" accessibility action,
#                or without JID the selected tab through the Window menu item of that name. Wait until the order has
#                changed and print it. Fails for a tab already at that end
#   close-all:   File > Close All Chats (⌥⌘W), closing every tab and the chat window
#
# Tab identity is the chat's JID when unique, which for a room's private chat is
# "{room-jid}/{nickname}". When the same JID is open under more than one account,
# each tab is account-qualified as "{jid}|{account-jid}" so the two are individually
# addressable. `list` prints whatever form is in use. Actions with a JID take that
# string or the JID without the account, which picks the first tab for that JID.
#
# The tab bar is an accessibility container (`.accessibilityElement(children:
# .contain)`), so each `chat-tab-{jid}` chip is one of its direct children.
# The script reads those children, because `entire contents` does not reach the
# chips on macOS 27. A chip is one element that hides its close button, so `close`
# uses the chip's named action.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

if [[ $# -lt 1 ]]; then
    echo "Usage: ducko-chat-tabs.sh <list|select|close|next|previous|move-left|move-right|close-all> [JID]" >&2
    exit 1
fi

ACTION="$1"
JID="${2:-}"

if [[ "$ACTION" == "select" || "$ACTION" == "close" ]] && [[ -z "$JID" ]]; then
    echo "Usage: ducko-chat-tabs.sh $ACTION <JID>" >&2
    exit 1
fi

RESULT=$(osascript - "$ACTION" "$JID" << APPLESCRIPT
$(ducko_as_handlers)

-- The identities of the tabs under tabBar, in order.
on tabOrder(tabBar)
    set tabList to {}
    tell application "System Events"
        repeat with elem in (UI elements of tabBar)
            try
                set elemId to value of attribute "AXIdentifier" of elem
                if elemId starts with "chat-tab-" then set end of tabList to my idSuffix("chat-tab-", elemId)
            end try
        end repeat
    end tell
    return tabList
end tabOrder

-- The tabs of tabList, one per line.
on tabListing(tabList)
    set listing to ""
    repeat with tabName in tabList
        set listing to listing & tabName & linefeed
    end repeat
    return listing
end tabListing

-- Performs the named action of tabChip, and returns whether the chip offers it. System Events names a SwiftUI named
-- action "Name:<name>" followed by its target and selector.
on performTabAction(tabChip, actionName)
    tell application "System Events"
        repeat with chipAction in (actions of tabChip)
            if (name of chipAction) starts with ("Name:" & actionName) then
                perform chipAction
                return true
            end if
        end repeat
    end tell
    return false
end performTabAction

on run argv
    set tabAction to item 1 of argv
    set tabJID to item 2 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
            $(ducko_as_find_scene_window "chat" "chatWin")
            if chatWin is missing value then return "ERROR: chat window not found"
            if tabAction is "list" or tabAction is "select" or tabAction is "close" then
                if tabAction is "select" then
                    $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
                end if
                $(ducko_as_find_element_by_id '"chat-tab-bar"' 'chatWin' 'chat tab bar not found' 'tabBar')
                if tabAction is "list" then return "LIST:" & (my tabListing(my tabOrder(tabBar)))
                set tabChip to my findChatTab(tabBar, tabJID)
                if tabChip is missing value then return "ERROR: tab not found"
                if tabAction is "select" then
                    click tabChip
                    return "ok"
                end if
                if my performTabAction(tabChip, "Close Tab") then return "ok"
                return "ERROR: the tab offers no Close Tab action"
            else if tabAction is "next" or tabAction is "previous" then
                -- Tab cycling acts on the focused chat window.
                $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
                if tabAction is "next" then
                    set itemName to "Select Next Tab"
                else
                    set itemName to "Select Previous Tab"
                end if
                try
                    click menu item itemName of menu 1 of menu bar item "Window" of menu bar 1
                on error
                    return "ERROR: " & itemName & " not found or disabled (needs two or more tabs)"
                end try
                return "ok"
            else if tabAction is "move-left" or tabAction is "move-right" then
                if tabAction is "move-left" then
                    set actionName to "Move Tab Left"
                    set stepBy to -1
                else
                    set actionName to "Move Tab Right"
                    set stepBy to 1
                end if
                if tabJID is "" then
                    -- The menu item acts on the focused chat window.
                    $(ducko_as_raise_scene_window "chat" "chat window not found" "chatWin")
                end if
                $(ducko_as_find_element_by_id '"chat-tab-bar"' 'chatWin' 'chat tab bar not found' 'tabBar')
                set startOrder to my tabOrder(tabBar)
                set movedTab to ""
                if tabJID is "" then
                    set moveItem to menu item actionName of menu 1 of menu bar item "Window" of menu bar 1
                    if not (enabled of moveItem) then return "ERROR: " & actionName & " is dimmed, as for a selected tab already at that end"
                    click moveItem
                else
                    set tabChip to my findChatTab(tabBar, tabJID)
                    if tabChip is missing value then return "ERROR: tab not found"
                    set movedTab to my idSuffix("chat-tab-", value of attribute "AXIdentifier" of tabChip)
                    if not (my performTabAction(tabChip, actionName)) then return "ERROR: the tab offers no " & actionName & " action, as for a tab already at that end"
                end if
                repeat 20 times
                    delay 0.25
                    -- The window title follows the selected tab, so find the window again on each pass.
$(ducko_as_find_scene_window "chat" "chatWin")
                    set tabBar to missing value
                    if chatWin is not missing value then set tabBar to my findByAttr(chatWin, "AXIdentifier", "chat-tab-bar", 0, 30)
                    if tabBar is not missing value then
                        try
                            set newOrder to my tabOrder(tabBar)
                            if my isMovedByOne(startOrder, newOrder, movedTab, stepBy) then return "MOVED:" & (my tabListing(newOrder))
                        end try
                    end if
                end repeat
                return "ERROR: the tab did not move"
            else if tabAction is "close-all" then
                try
                    click menu item "Close All Chats" of menu 1 of menu bar item "File" of menu bar 1
                on error
                    return "ERROR: Close All Chats not found or disabled"
                end try
                return "ok"
            else
                return "ERROR: unknown action: " & tabAction
            end if
        end tell
    end tell
end run
APPLESCRIPT
)

case "$RESULT" in
    LIST:*)  printf '%s' "${RESULT#LIST:}" ;;
    MOVED:*) echo "Tab moved, tabs now in this order:"; printf '%s\n' "${RESULT#MOVED:}" ;;
    ok)      echo "Tab action '$ACTION' ${JID:+for $JID }succeeded" ;;
    *)       echo "$RESULT" >&2; exit 1 ;;
esac
