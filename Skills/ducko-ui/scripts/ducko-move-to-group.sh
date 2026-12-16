#!/bin/bash
# Move a contact into a group from their row's context menu (Move to Group), add them to one with --add (Add to Group,
# the menu's Option alternate), take them out of every group with --none, or name a new group with --new. A move
# leaves the group of the row it starts on, so for a contact in several groups pass --from with that group. Succeeds
# once the row's menu checks exactly the groups the change leaves the contact in. Fails with the Contacts notice or the
# New Group window's error, or after 15 seconds without that change. A pinned contact is refused, since its row
# belongs to no group.
# Usage: ducko-move-to-group.sh <jid> <group|--none|--new NAME> [--from GROUP] [--add] [--account ACCOUNT_JID]
#   --from GROUP: start on the contact's row in GROUP's section, expanding it when collapsed
#   --account ACCOUNT_JID: the account whose contact it is, when the JID is on more than one
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

usage() {
    echo "Usage: ducko-move-to-group.sh <jid> <group|--none|--new NAME> [--from GROUP] [--add] [--account ACCOUNT_JID]" >&2
    exit 1
}

[[ $# -ge 2 && "$1" != --* ]] || usage
CONTACT_JID="$1"
shift
case "$1" in
    --none) MODE="none"; NAME=""; shift ;;
    --new)
        # The trimmed name is typed and expected, as the New Group window trims what it saves. Typing the name as given
        # would let macOS turn two spaces after a word into a period and a space.
        [[ $# -ge 2 && -n "$(ducko_trim "$2")" ]] || usage
        MODE="new"; NAME="$(ducko_trim "$2")"; shift 2 ;;
    --*) usage ;;
    *) MODE="group"; NAME="$1"; shift ;;
esac
FROM=""
ADD="false"
ACCOUNT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --from) [[ $# -ge 2 ]] || usage; FROM="$2"; shift 2 ;;
        --add) ADD="true"; shift ;;
        --account) [[ $# -ge 2 ]] || usage; ACCOUNT="$2"; shift 2 ;;
        *) usage ;;
    esac
done
[[ "$MODE" != none || "$ADD" == false ]] || usage
ducko_require_single_app

RESULT=$(osascript - "$CONTACT_JID" "$MODE" "$NAME" "$FROM" "$ADD" "$ACCOUNT" << APPLESCRIPT
$(ducko_as_handlers)

-- Whether elemId is a row id of the contact, on the account acct or, when acct is "", on any.
on isContactRowId(elemId, jid, acct)
    set rowPrefix to "contact-row-" & jid
    if my isExactly(acct, "") then return (my isExactly(elemId, rowPrefix)) or (my startsExactly(elemId, rowPrefix & "|"))
    return my isExactly(elemId, rowPrefix & "|" & acct)
end isContactRowId

-- The section headers and the rows of the contact under el, top to bottom, each as {header or row, its id, the element}.
on listEntries(el, jid, acct, depth)
    set acc to {}
    tell application "System Events"
        if depth > 30 then return acc
        try
            repeat with c in (UI elements of el)
                set elemId to missing value
                try
                    set elemId to value of attribute "AXIdentifier" of c
                end try
                if my startsExactly(elemId, "contact-list-group-header-") or my isExactly(elemId, "contact-list-pinned-header") then
                    set end of acc to {"header", elemId, contents of c}
                else if my isContactRowId(elemId, jid, acct) then
                    set end of acc to {"row", elemId, contents of c}
                else
                    set acc to acc & (my listEntries(c, jid, acct, depth + 1))
                end if
            end repeat
        end try
    end tell
    return acc
end listEntries

-- The row of the contact: the first one under the header of fromGroup, or under any header when fromGroup is "". Returns
-- {the row, its id}, or the text "pinned", "ambiguous" or "none".
on pickRow(entries, fromGroup)
    set currentHeader to ""
    set rowIds to {}
    set picked to missing value
    repeat with entry in entries
        if item 1 of entry is "header" then
            set currentHeader to item 2 of entry
        else
            if my isExactly(currentHeader, "contact-list-pinned-header") then return "pinned"
            if (my countOf(item 2 of entry, rowIds)) is 0 then set end of rowIds to (item 2 of entry) as text
            if picked is missing value and (my isExactly(fromGroup, "") or my isExactly(currentHeader, "contact-list-group-header-" & fromGroup)) then set picked to {item 3 of entry, item 2 of entry}
        end if
    end repeat
    if (count of rowIds) > 1 then return "ambiguous"
    if picked is missing value then return "none"
    return picked
end pickRow

on isCollapsed(headerElem)
    tell application "System Events"
        try
            return (value of headerElem) is "Collapsed"
        end try
    end tell
    return false
end isCollapsed

-- The items of a group submenu that name a group: titled, and none of the built-in items, such as No Group.
on groupItems(submenuElem)
    set acc to {}
    tell application "System Events"
        repeat with c in (menu items of submenuElem)
            set itemName to missing value
            set itemId to ""
            try
                set itemName to name of c
            end try
            try
                set itemId to value of attribute "AXIdentifier" of c
            end try
            if itemName is not missing value and itemName is not "" and (my countOf(itemId, {"contact-context-no-group", "contact-context-new-group", "contact-context-add-new-group"})) is 0 then set end of acc to contents of c
        end repeat
    end tell
    return acc
end groupItems

on itemWithId(submenuElem, itemId)
    tell application "System Events"
        repeat with c in (menu items of submenuElem)
            try
                if my isExactly(value of attribute "AXIdentifier" of c, itemId) then return contents of c
            end try
        end repeat
    end tell
    return missing value
end itemWithId

-- Opens the menu of the row and returns its own item titled itemTitle (Move to Group, or Add to Group while Option is
-- held), or missing value.
-- The menu stays open either way; the caller closes it.
on openGroupItem(rowElem, itemTitle, win)
    tell application "System Events"
        perform action "AXShowMenu" of rowElem
        delay 0.5
        tell process "DuckoUITest"
            repeat with m in menus
                set found to my findMenuItemByName(m, itemTitle)
                if found is not missing value then return found
            end repeat
            -- The menu can hang off the table instead.
            return my findTopMenuItemInWindow(win, itemTitle)
        end tell
    end tell
    return missing value
end openGroupItem

-- The groups the menu of the row checks under Move to Group, read with the menu open, which is then closed.
on checkedGroups(rowElem, win)
    set moveItem to my openGroupItem(rowElem, "Move to Group", win)
    if moveItem is missing value then
        tell application "System Events" to tell process "DuckoUITest" to key code 53
        return missing value
    end if
    set acc to {}
    tell application "System Events"
        repeat with c in (my groupItems(menu 1 of moveItem))
            set mark to ""
            try
                set mark to value of attribute "AXMenuItemMarkChar" of c
            end try
            if mark is not missing value and mark is not "" then set end of acc to (name of c) as text
        end repeat
        tell process "DuckoUITest" to key code 53
    end tell
    delay 0.3
    return acc
end checkedGroups

-- Whether two lists of names hold the same names, compared exactly.
on sameNames(namesA, namesB)
    if (count of namesA) is not (count of namesB) then return false
    repeat with nameA in namesA
        if (my countOf(contents of nameA, namesB)) is 0 then return false
    end repeat
    return true
end sameNames

-- The row of the contact in the section of fromGroup, or with fromGroup "" its first row shown. Expands the section of
-- fromGroup when collapsed, or with fromGroup "" each collapsed section in turn until a row shows. Returns the pickRow
-- entry, or an error text.
on findRow(listElem, contactJid, acct, fromGroup)
    tell application "System Events"
        repeat with attempt from 1 to 20
            set entries to my listEntries(listElem, contactJid, acct, 0)
            set picked to my pickRow(entries, fromGroup)
            if class of picked is list then return picked
            if picked is "pinned" then return "ERROR: " & contactJid & " is pinned; unpin it first"
            if picked is "ambiguous" then return "ERROR: " & contactJid & " is listed for more than one account; pass --account"
            set toExpand to missing value
            repeat with entry in entries
                if item 1 of entry is "header" and my isCollapsed(item 3 of entry) then
                    if my isExactly(fromGroup, "") or my isExactly(item 2 of entry, "contact-list-group-header-" & fromGroup) then
                        set toExpand to item 3 of entry
                        exit repeat
                    end if
                end if
            end repeat
            if toExpand is missing value then
                if my isExactly(fromGroup, "") then return "ERROR: no row of " & contactJid & " found"
                return "ERROR: no row of " & contactJid & " under the " & fromGroup & " header"
            end if
            perform action "AXPress" of toExpand
            delay 0.5
        end repeat
    end tell
    return "ERROR: no row of " & contactJid & " found"
end findRow

-- The row of the contact under the header of a group the change leaves them in, or of Ungrouped when it leaves them in
-- none, expanding that header when collapsed. Other sections stay as they are. Returns the pickRow entry, or "none".
on rowUnderExpectedHeader(listElem, contactJid, acct, expected)
    set wanted to expected
    if (count of expected) is 0 then set wanted to {"Ungrouped"}
    repeat with wantedName in wanted
        set picked to my findRow(listElem, contactJid, acct, contents of wantedName)
        if class of picked is list then return picked
    end repeat
    return "none"
end rowUnderExpectedHeader

on run argv
    set contactJid to item 1 of argv
    set moveMode to item 2 of argv
    set groupName to item 3 of argv
    set fromGroup to item 4 of argv
    set isAdd to (item 5 of argv) is "true"
    set acct to item 6 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "contacts" "Contacts window not found" "contactWin")
            if (my findByAttr(contactWin, "AXIdentifier", "roster-notice", 0, 30)) is not missing value then return "ERROR: the Contacts window already shows a notice; dismiss it with ducko-dismiss-roster-notice.sh"
            $(ducko_as_find_element_by_id '"contact-list"' 'contactWin' 'contact list not found' 'listElem')

            set picked to my findRow(listElem, contactJid, acct, fromGroup)
            if class of picked is not list then return picked
            set rowElem to item 1 of picked

            set current to my checkedGroups(rowElem, contactWin)
            if current is missing value then return "ERROR: the menu of the row has no Move to Group"

            -- The groups the change leaves the contact in.
            if moveMode is "none" then
                set expected to {}
            else
                if (my countOf(groupName, current)) > 0 then return "ERROR: " & contactJid & " is already in " & groupName
                if isAdd then
                    set expected to current & {groupName}
                else
                    if (count of current) > 1 and my isExactly(fromGroup, "") then return "ERROR: " & contactJid & " is in several groups; pass --from with the group to move out of"
                    set expected to {groupName}
                    if (my countOf(fromGroup, current)) > 0 then
                        set expected to {}
                        repeat with held in current
                            if not (my isExactly(contents of held, fromGroup)) then set end of expected to contents of held
                        end repeat
                        set end of expected to groupName
                    end if
                end if
            end if

            set submenuTitle to "Move to Group"
            if isAdd then
                set submenuTitle to "Add to Group"
                key down option
                delay 0.2
            end if
            set choiceError to missing value
            -- The menu counts as open from the moment it is asked for, so an error while finding the item still closes it.
            set menuOpen to true
            try
                set groupItem to my openGroupItem(rowElem, submenuTitle, contactWin)
                if groupItem is missing value then
                    set choiceError to "ERROR: the menu of the row has no " & submenuTitle
                else
                    set groupSubmenu to menu 1 of groupItem
                    set choice to missing value
                    if moveMode is "none" then
                        set choice to my itemWithId(groupSubmenu, "contact-context-no-group")
                    else if moveMode is "new" then
                        if isAdd then
                            set choice to my itemWithId(groupSubmenu, "contact-context-add-new-group")
                        else
                            set choice to my itemWithId(groupSubmenu, "contact-context-new-group")
                        end if
                    else
                        set matches to {}
                        repeat with candidate in (my groupItems(groupSubmenu))
                            if my isExactly(name of candidate, groupName) then set end of matches to contents of candidate
                        end repeat
                        if (count of matches) is 1 then set choice to item 1 of matches
                    end if
                    if choice is missing value then
                        if moveMode is "group" then
                            set choiceError to "ERROR: " & submenuTitle & " lists no single group named " & groupName
                        else
                            set choiceError to "ERROR: " & submenuTitle & " has no item for the change"
                        end if
                    else
                        click choice
                        set menuOpen to false
                    end if
                end if
            on error errorMessage
                set choiceError to "ERROR: " & errorMessage
            end try
            -- Option is released here only, however the choice ended, and before Escape: Escape with Option still held
            -- leaves the menu open.
            if isAdd then key up option
            if choiceError is not missing value then
                if menuOpen then key code 53
                return choiceError
            end if
            delay 0.5

            if moveMode is "new" then
                -- The identifier is always account-qualified, so the separator keeps a longer address from matching.
                set windowPrefix to "new-group-window-move-" & contactJid & "|"
                if isAdd then set windowPrefix to "new-group-window-add-" & contactJid & "|"
$(ducko_as_await_content_window 'windowPrefix' 'acct' 10 'the New Group window did not open' 'more than one New Group window is open for this contact' 'groupWin' 'groupWinId')
$(ducko_as_fill_field_by_id '"new-group-field"' 'groupWin' 'groupName' 'New Group field not found')
$(ducko_as_click_element_by_id '"new-group-button"' 'groupWin' 'New Group button not found')
            end if

            -- Wait until the menu of the row checks the expected groups, or for the error the app shows.
            set groupWin to missing value
            set settleDeadline to (current date) + 15
            repeat
                delay 1
                if moveMode is "new" then
$(ducko_as_find_content_window 'windowPrefix' 'acct' 'groupWin' 'groupWinId')
                    if groupWin is not missing value then
                        set groupError to my findByAttr(groupWin, "AXIdentifier", "new-group-error", 0, 30)
                        if groupError is not missing value then
                            set groupErrorText to "the New Group window shows an error"
                            try
                                set groupErrorText to (value of groupError) as text
                            end try
                            return "ERROR: " & groupErrorText
                        end if
                    end if
                end if
$(ducko_as_return_notice contactWin '"roster-notice"' 'the Contacts window shows a notice')
                if groupWin is missing value or moveMode is not "new" then
                    -- Any row of the contact shows every group. The section they moved into may be collapsed.
                    set picked to my pickRow(my listEntries(listElem, contactJid, acct, 0), "")
                    if class of picked is not list then set picked to my rowUnderExpectedHeader(listElem, contactJid, acct, expected)
                    if class of picked is list then
                        set checkedNow to my checkedGroups(item 1 of picked, contactWin)
                        if checkedNow is not missing value and my sameNames(checkedNow, expected) then return "ok"
                    end if
                end if
                if (current date) > settleDeadline then return "ERROR: the groups of the contact did not change as expected"
            end repeat
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Changed the groups of $CONTACT_JID"
