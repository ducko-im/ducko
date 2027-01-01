#!/bin/bash
# Shared helper functions for ducko-ui automation scripts.
# Source this file: source "$SCRIPT_DIR/ducko-helpers.sh"
#
# AppleScript snippet generators output code for use inside a
# `tell process "DuckoUITest"` block. The calling script uses an unquoted
# heredoc (<< APPLESCRIPT) so that $() expansions are evaluated by the shell.
#
# The element-finding snippets call recursive `my findByAttr` /
# `my findByRoleAndName` / `my collectStaticTexts` handlers instead of
# `entire contents`, which silently truncates the deeply-nested SwiftUI /
# NSTableView accessibility trees on macOS 26 (contact/room rows, Welcome
# fields, chat transcript). Each osascript block that uses these snippets must
# emit `$(ducko_as_handlers)` at its top level (before `on run`) so the
# handlers are defined — a block missing them fails with "handler not defined".

# --- AppleScript top-level handler definitions ---

# Recursive UI-element-tree handlers, defined at script top level (handlers
# cannot live inside a `tell process` block). Emit once per osascript block.
ducko_as_handlers() {
    cat << 'EOF'
-- The code points of textValue as a list, or missing value when it is not text.
on codePoints(textValue)
    try
        if (class of textValue) is not text then return missing value
    on error
        return missing value
    end try
    if (length of textValue) is 0 then return {}
    set pointIds to id of textValue
    if (class of pointIds) is not list then set pointIds to {pointIds}
    return pointIds
end codePoints

-- Whether textA is exactly textB, compared code point by code point. AppleScript compares text by its collation,
-- which equates more than case even inside considering clauses, such as "ß" and "ss", hiragana and katakana, or
-- fullwidth and ASCII letters, so an identifier compared that way can match one that carries another JID. A value
-- that is not text matches nothing.
on isExactly(textA, textB)
    set pointsA to my codePoints(textA)
    set pointsB to my codePoints(textB)
    if pointsA is missing value or pointsB is missing value then return false
    return pointsA is pointsB
end isExactly

-- Whether the code points of textA start with those of prefixText, as isExactly compares. Every text starts with an
-- empty prefix, and a value that is not text starts with nothing.
on startsExactly(textA, prefixText)
    set pointsA to my codePoints(textA)
    set prefixPoints to my codePoints(prefixText)
    if pointsA is missing value or prefixPoints is missing value then return false
    set prefixCount to count of prefixPoints
    if prefixCount is 0 then return true
    if (count of pointsA) < prefixCount then return false
    return (items 1 thru prefixCount of pointsA) is prefixPoints
end startsExactly

-- Compares the attribute exactly (isExactly), so a lookup by an identifier that carries a JID finds only that JID's
-- element.
on findByAttr(el, attrName, attrValue, depth, maxDepth)
    tell application "System Events"
        if depth > maxDepth then return missing value
        try
            repeat with c in (UI elements of el)
                try
                    if my isExactly(value of attribute attrName of c, attrValue) then return c
                end try
                set found to my findByAttr(c, attrName, attrValue, depth + 1, maxDepth)
                if found is not missing value then return found
            end repeat
        end try
    end tell
    return missing value
end findByAttr

-- Searches only the sheets of a window, so a polling loop does not walk the contents of the window itself each time.
on findInSheets(win, identifierWanted)
    tell application "System Events"
        try
            repeat with s in sheets of win
                set found to my findByAttr(s, "AXIdentifier", identifierWanted, 0, 30)
                if found is not missing value then return found
            end repeat
        end try
    end tell
    return missing value
end findInSheets

-- Whether elemId is the id of a chat tab chip for jid, compared exactly. The id is "chat-tab-{jid}", account-qualified
-- as "chat-tab-{jid}|{account-jid}" when the JID is open under more than one account, so a JID without the account matches
-- both. A room occupant's nickname can hold a "|" too, so what follows one counts as an account only with an "@" and
-- without another "|".
on isChatTabId(elemId, jid)
    set tabId to "chat-tab-" & jid
    if my isExactly(elemId, tabId) then return true
    if not (my startsExactly(elemId, tabId & "|")) or (length of elemId) is (length of tabId) + 1 then return false
    set accountPart to my idSuffix(tabId & "|", elemId)
    return accountPart contains "@" and accountPart does not contain "|"
end isChatTabId

-- Whether newOrder is startOrder with two neighbors swapped, which moves movedTab by stepBy. An empty movedTab stands for
-- any tab. Tabs opened in the meantime follow the others.
on isMovedByOne(startOrder, newOrder, movedTab, stepBy)
    set startCount to count of startOrder
    if (count of newOrder) < startCount then return false
    set firstPlace to 1
    repeat while firstPlace < startCount and my isExactly(item firstPlace of newOrder, item firstPlace of startOrder)
        set firstPlace to firstPlace + 1
    end repeat
    if firstPlace is startCount then return false
    if not (my isExactly(item firstPlace of newOrder, item (firstPlace + 1) of startOrder)) then return false
    if not (my isExactly(item (firstPlace + 1) of newOrder, item firstPlace of startOrder)) then return false
    repeat with laterPlace from (firstPlace + 2) to startCount
        if not (my isExactly(item laterPlace of newOrder, item laterPlace of startOrder)) then return false
    end repeat
    if movedTab is "" then return true
    if stepBy > 0 then return my isExactly(item firstPlace of startOrder, movedTab)
    return my isExactly(item (firstPlace + 1) of startOrder, movedTab)
end isMovedByOne

-- The first chat tab chip for jid (isChatTabId). A chip is a direct child of chat-tab-bar.
on findChatTab(tabBar, jid)
    tell application "System Events"
        try
            repeat with c in (UI elements of tabBar)
                try
                    if my isChatTabId(value of attribute "AXIdentifier" of c, jid) then return contents of c
                end try
            end repeat
        end try
    end tell
    return missing value
end findChatTab

on findByRoleAndName(el, roleWanted, nameWanted, depth, maxDepth)
    tell application "System Events"
        if depth > maxDepth then return missing value
        try
            repeat with c in (UI elements of el)
                try
                    if (role of c) is roleWanted and (name of c) is nameWanted then return c
                end try
                set found to my findByRoleAndName(c, roleWanted, nameWanted, depth + 1, maxDepth)
                if found is not missing value then return found
            end repeat
        end try
    end tell
    return missing value
end findByRoleAndName

-- The item of menu m named nameWanted, among its own items only, not those of its submenus.
on findMenuItemByName(m, nameWanted)
    tell application "System Events"
        try
            repeat with c in (menu items of m)
                try
                    if my isExactly(name of c, nameWanted) then return contents of c
                end try
            end repeat
        end try
    end tell
    return missing value
end findMenuItemByName

-- The item named nameWanted among the own items of a menu open inside win, such as a context menu that hangs off a
-- table, leaving out the menus of submenus.
on findTopMenuItemInWindow(win, nameWanted)
    tell application "System Events"
        repeat with m in (my collectByRole(win, "AXMenu", 0, 30))
            set parentRole to ""
            try
                set parentRole to role of (value of attribute "AXParent" of m)
            end try
            if parentRole is not "AXMenuItem" then
                set found to my findMenuItemByName(m, nameWanted)
                if found is not missing value then return found
            end if
        end repeat
    end tell
    return missing value
end findTopMenuItemInWindow

-- Matches a button by its title, falling back to AXDescription when the title is empty (confirmation dialog
-- buttons carry their label only there).
on findButtonByLabel(el, labelWanted, depth, maxDepth)
    tell application "System Events"
        if depth > maxDepth then return missing value
        try
            repeat with c in (UI elements of el)
                try
                    if (role of c) is "AXButton" then
                        set buttonLabel to missing value
                        try
                            set buttonLabel to value of attribute "AXTitle" of c
                        end try
                        if buttonLabel is missing value or buttonLabel is "" then set buttonLabel to value of attribute "AXDescription" of c
                        if buttonLabel is labelWanted then return c
                    end if
                end try
                set found to my findButtonByLabel(c, labelWanted, depth + 1, maxDepth)
                if found is not missing value then return found
            end repeat
        end try
    end tell
    return missing value
end findButtonByLabel

-- Whether elemId is the id of the Preferences > Accounts row for accountJid, compared exactly, or of any account row
-- when accountJid is "".
on isAccountRowId(elemId, accountJid)
    if my isExactly(accountJid, "") then return my startsExactly(elemId, "account-row-")
    return my isExactly(elemId, "account-row-" & accountJid)
end isAccountRowId

-- An element of the Preferences > Accounts row for accountJid, or of the first row when accountJid is ""
-- (isAccountRowId). Rows carry the JID in their identifier, so a row showing a display name is found as well.
on findAccountRow(el, accountJid, depth, maxDepth)
    tell application "System Events"
        if depth > maxDepth then return missing value
        try
            repeat with c in (UI elements of el)
                try
                    if my isAccountRowId(value of attribute "AXIdentifier" of c, accountJid) then return c
                end try
                set found to my findAccountRow(c, accountJid, depth + 1, maxDepth)
                if found is not missing value then return found
            end repeat
        end try
    end tell
    return missing value
end findAccountRow

on collectStaticTexts(el, depth, maxDepth)
    set acc to {}
    tell application "System Events"
        if depth > maxDepth then return acc
        try
            repeat with c in (UI elements of el)
                try
                    if (role of c) is "AXStaticText" then set end of acc to (contents of c)
                end try
                set acc to acc & (my collectStaticTexts(c, depth + 1, maxDepth))
            end repeat
        end try
    end tell
    return acc
end collectStaticTexts

-- The static texts under root whose value holds msgText. An empty msgText matches every text with a value,
-- which takes a check of its own, since no text "contains" an empty one in AppleScript.
on messageTextsContaining(root, msgText)
    set matchingTexts to {}
    tell application "System Events"
        repeat with mt in (my collectStaticTexts(root, 0, 30))
            try
                set shownText to value of mt
                if shownText contains msgText or (msgText is "" and shownText is not missing value) then set end of matchingTexts to contents of mt
            end try
        end repeat
    end tell
    return matchingTexts
end messageTextsContaining

-- The identifier of the message bubble that el is or lies in, or missing value outside a bubble.
on bubbleIdAround(el)
    tell application "System Events"
        set walker to el
        repeat 30 times
            try
                set walkerId to value of attribute "AXIdentifier" of walker
                if my startsExactly(walkerId, "message-bubble-") then return walkerId
            end try
            try
                set walker to value of attribute "AXParent" of walker
            on error
                return missing value
            end try
        end repeat
    end tell
    return missing value
end bubbleIdAround

on collectByRole(el, roleWanted, depth, maxDepth)
    set acc to {}
    tell application "System Events"
        if depth > maxDepth then return acc
        try
            repeat with c in (UI elements of el)
                try
                    if (role of c) is roleWanted then set end of acc to (contents of c)
                end try
                set acc to acc & (my collectByRole(c, roleWanted, depth + 1, maxDepth))
            end repeat
        end try
    end tell
    return acc
end collectByRole

-- The identifiers under el that start with prefixWanted, compared exactly (startsExactly). An element that matches is
-- not searched further, so the children of a row cannot repeat the identifier of the row.
on collectIdentifiers(el, prefixWanted, depth, maxDepth)
    set acc to {}
    tell application "System Events"
        if depth > maxDepth then return acc
        try
            repeat with c in (UI elements of el)
                set matched to false
                try
                    set elemId to value of attribute "AXIdentifier" of c
                    if my startsExactly(elemId, prefixWanted) then
                        set end of acc to elemId
                        set matched to true
                    end if
                end try
                if not matched then set acc to acc & (my collectIdentifiers(c, prefixWanted, depth + 1, maxDepth))
            end repeat
        end try
    end tell
    return acc
end collectIdentifiers

-- The one item of menuElement named exactly accountWanted (isExactly), else the one item whose name contains it, as
-- AppleScript compares by default. So "Work" never picks "Work Archive" by its position in the menu. Returns the text
-- "none" when no item matches, and "ambiguous" when several do, as when two accounts share a display name. Callers
-- tell those apart from an item by its class. With submenusOnly, only items that open a submenu count, for a menu that
-- lists other items, such as statuses, beside its account submenus.
on accountMenuItem(menuElement, accountWanted, submenusOnly)
    tell application "System Events"
        set exactMatches to {}
        set candidates to {}
        repeat with menuEntry in (menu items of menuElement)
            set entryName to missing value
            try
                if not submenusOnly or (count of menus of menuEntry) > 0 then set entryName to name of menuEntry
            end try
            if entryName is not missing value then
                if my isExactly(entryName, accountWanted) then set end of exactMatches to contents of menuEntry
                if entryName contains accountWanted then set end of candidates to contents of menuEntry
            end if
        end repeat
    end tell
    if (count of exactMatches) is 1 then return item 1 of exactMatches
    if (count of exactMatches) > 1 then return "ambiguous"
    if (count of candidates) is 0 then return "none"
    if (count of candidates) > 1 then return "ambiguous"
    return item 1 of candidates
end accountMenuItem

-- The part of idText after prefixText, such as the JID in "room-row-{jid}".
on idSuffix(prefixText, idText)
    set idString to idText as text
    return text ((length of prefixText) + 1) thru -1 of idString
end idSuffix

-- How often textItem occurs in listItems, compared exactly (isExactly).
on countOf(textItem, listItems)
    set occurrences to 0
    repeat with listItem in listItems
        if my isExactly(contents of listItem, textItem) then set occurrences to occurrences + 1
    end repeat
    return occurrences
end countOf

-- The texts under el in tree order: the value of each static text and the title, else the description, of each link.
-- Empty texts are left out.
on collectTextValues(el, depth, maxDepth)
    set acc to {}
    tell application "System Events"
        if depth > maxDepth then return acc
        try
            repeat with c in (UI elements of el)
                set textValue to missing value
                try
                    set elementRole to role of c
                    if elementRole is "AXStaticText" then
                        set textValue to value of c
                    else if elementRole is "AXLink" then
                        set textValue to title of c
                        if textValue is missing value or textValue is "" then set textValue to description of c
                    end if
                end try
                if textValue is not missing value and textValue is not "" then set end of acc to (textValue as text)
                set acc to acc & (my collectTextValues(c, depth + 1, maxDepth))
            end repeat
        end try
    end tell
    return acc
end collectTextValues

-- The text right after the label labelText under root, the value of a row such as LabeledContent shows. Returns
-- missing value when the label is absent. Returns "" when no text follows it, or when the next text is one of
-- stopTexts, the texts of the rows below, as while the row's value is still loading.
on rowValue(root, labelText, stopTexts)
    set texts to my collectTextValues(root, 0, 30)
    set textCount to count of texts
    repeat with textIndex from 1 to textCount
        if my isExactly(item textIndex of texts, labelText) then
            if textIndex is textCount then return ""
            set nextText to item (textIndex + 1) of texts
            if (my countOf(nextText, stopTexts)) > 0 then return ""
            return nextText
        end if
    end repeat
    return missing value
end rowValue

-- The disclosure triangle of the collapsible Form section whose header is sectionHeader, or missing value when the
-- section shows none, which leaves the header to toggle it. The triangle sits beside the header, so the search climbs
-- a few levels from it. A form here has one collapsible section, so the first triangle found is that section's.
on sectionDisclosure(sectionHeader)
    tell application "System Events"
        try
            if (role of sectionHeader) is "AXDisclosureTriangle" then return sectionHeader
        end try
        set ancestor to sectionHeader
        repeat 3 times
            try
                set ancestor to value of attribute "AXParent" of ancestor
            on error
                return missing value
            end try
            set found to my findByAttr(ancestor, "AXRole", "AXDisclosureTriangle", 0, 2)
            if found is not missing value then return found
        end repeat
    end tell
    return missing value
end sectionDisclosure

-- Whether a disclosure triangle shows its section expanded.
on isDisclosed(disclosure)
    tell application "System Events"
        try
            return ((value of disclosure) as integer) is 1
        end try
    end tell
    return false
end isDisclosed

-- Picks the room row a join produced from the matching room-row ids. An id repeats once per account that lists the
-- room. For a room JID, the pick is its row as soon as it is listed. For a bare name, it is a row listed more often
-- than before the submit, since a room joined already keeps its row. Once past the deadline, it is the one room
-- listed. Returns the row id, "" to keep waiting, "ambiguous" when several rooms of the name are listed, or "none".
on pickRoomRow(matchingRows, priorRows, isJid, pastDeadline)
    if isJid and (count of matchingRows) > 0 then return (item 1 of matchingRows) as text
    set distinctRows to {}
    repeat with rowId in matchingRows
        set rowText to (contents of rowId) as text
        if (not isJid) and ((my countOf(rowText, matchingRows)) > (my countOf(rowText, priorRows))) then return rowText
        if (my countOf(rowText, distinctRows)) is 0 then set end of distinctRows to rowText
    end repeat
    if not pastDeadline then return ""
    if (count of distinctRows) is 1 then return item 1 of distinctRows
    if (count of distinctRows) > 1 then return "ambiguous"
    return "none"
end pickRoomRow

-- What barItem in the menu bar reads when it is the running call's, such as "Call with Bob, Connecting…", else "".
on callItemLabel(barItem)
    tell application "System Events"
        repeat with attributeName in {"AXTitle", "AXDescription"}
            try
                set labelText to value of attribute (contents of attributeName) of barItem
                if labelText starts with "Call with " then return labelText
            end try
        end repeat
    end tell
    return ""
end callItemLabel

-- callItemLabel of the call's item in the menu bar, or "" while there is none.
on runningCallLabel()
    tell application "System Events" to tell process "DuckoUITest"
        try
            repeat with barItem in menu bar items of menu bar 2
                set labelText to my callItemLabel(contents of barItem)
                if labelText is not "" then return labelText
            end repeat
        end try
    end tell
    return ""
end runningCallLabel
EOF
}

# A handler that lowercases text, lowercasedText(textValue), as Swift's lowercased() does: each character by Unicode's
# mapping, without regard to the locale or the characters around it. NSString's lowercaseString of a whole string
# applies the final-sigma rule, turning "ΟΔΟΣ" into "οδος" where Swift gives "οδοσ", so the handler lowercases one
# character at a time. It calls Foundation, so emit it at the very top of the osascript block, before
# `$(ducko_as_handlers)`, since its `use` statements must start the script.
ducko_as_lowercase_handler() {
    cat << 'EOF'
use AppleScript version "2.4"
use framework "Foundation"
use scripting additions

on lowercasedText(textValue)
    set lowered to ""
    repeat with oneCharacter in (characters of textValue)
        set lowered to lowered & (((current application's NSString's stringWithString:(contents of oneCharacter))'s lowercaseString()) as text)
    end repeat
    return lowered
end lowercasedText
EOF
}

# --- AppleScript snippet generators ---

# The identifier SwiftUI gives the Settings window, whose title follows the selected tab.
DUCKO_SETTINGS_SCENE="com_apple_SwiftUI_Settings_window"

# Stop unless the app is frontmost and the window is its main window, since keystrokes, menu shortcuts and the Escape
# that closes a context menu go to whatever window is key. Emit it inside `tell process`.
# Args: window_var window_description
ducko_as_require_front_window() {
    local window_var="$1"
    local window_description="$2"
    cat << EOF
            if not frontmost then return "ERROR: DuckoUITest is not the frontmost app"
            if (value of attribute "AXMain" of ${window_var}) is not true then return "ERROR: ${window_description} is not in front"
EOF
}

# Require the front window to be one with a find bar, the chat window or Chat History, and set the AppleScript
# variables frontWin to it and sceneId to its scene id. Emit it inside `tell process`.
ducko_as_require_find_window() {
    cat << EOF
            set frontWin to missing value
            try
                set frontWin to window 1
            end try
            if frontWin is missing value then return "ERROR: no DuckoUITest window"
            set sceneId to ""
            try
                set sceneId to value of attribute "AXIdentifier" of frontWin
            end try
            if sceneId is not "chat" and sceneId is not "transcripts" then return "ERROR: the front window is neither the chat window nor Chat History"
$(ducko_as_require_front_window "frontWin" "the front window")
EOF
}

# Find a window by its scene id (such as `contacts` or `chat`), which is the window's own
# AXIdentifier. One Apple event per window, so it suits a polling loop, unlike
# ducko_as_find_content_window's walk of each window's contents.
# Sets the AppleScript variable $var_name (default: targetWin), or sets it to missing value when no window matches.
# Emit it inside `tell process`.
# Args: scene_id [var_name]
ducko_as_find_scene_window() {
    ducko_as_find_scene_window_expr "\"$1\"" "${2:-targetWin}"
}

# ducko_as_find_scene_window for a scene id held in an AppleScript expression, such as a variable name.
# The loop has its own variable, since a loop that matches nothing leaves its variable at the last window.
# Args: scene_expr [var_name]
ducko_as_find_scene_window_expr() {
    local scene_expr="$1"
    local var_name="${2:-targetWin}"
    cat << EOF
            set ${var_name} to missing value
            repeat with candidateWin in windows
                try
                    if (value of attribute "AXIdentifier" of candidateWin) is ${scene_expr} then
                        set ${var_name} to contents of candidateWin
                        exit repeat
                    end if
                end try
            end repeat
EOF
}

# Wait up to timeout seconds for a window with the given scene id. Emit it inside `tell process`.
# Args: scene_id timeout error_msg [var_name]
ducko_as_await_scene_window() {
    local scene_id="$1"
    local timeout="$2"
    local error_msg="$3"
    local var_name="${4:-targetWin}"
    cat << EOF
            set windowDeadline to (current date) + ${timeout}
            repeat
EOF
    ducko_as_find_scene_window "$scene_id" "$var_name"
    cat << EOF
                if ${var_name} is not missing value then exit repeat
                if (current date) > windowDeadline then return "ERROR: ${error_msg}"
                delay 0.3
            end repeat
EOF
}

# Find the window whose content carries an identifier that starts with prefix_expr, as a window opened for a value
# does, such as Contact Info's contact-info-window-{jid}|{account-jid} or a room's invite-window-{room-jid}|{account-jid}.
# account_expr is the rest of the identifier, or "" for any. Both are AppleScript expressions, such as variable names.
# Both compare exactly (isExactly), so a JID that differs from another only in ways AppleScript ignores picks no other
# window. The identifier sits near the top of its window, so the walk of each window stays shallow.
# Sets the AppleScript variables $var_name to the window and $id_var to its identifier, both missing value when no
# window matches. Sets contentIds to the matching identifier of each matching window. It holds more than one when
# windows for several accounts match, or two windows for one contact share an identifier, as New Group windows
# opened from different groups do.
# Emit it inside `tell process`.
# Args: prefix_expr account_expr [var_name] [id_var]
ducko_as_find_content_window() {
    local prefix_expr="$1"
    local account_expr="$2"
    local var_name="${3:-targetWin}"
    local id_var="${4:-targetWinId}"
    cat << EOF
                set ${var_name} to missing value
                set ${id_var} to missing value
                set contentIds to {}
                repeat with candidateWin in windows
                    set windowContentId to missing value
                    repeat with foundId in (my collectIdentifiers(candidateWin, ${prefix_expr}, 0, 4))
                        set foundText to (contents of foundId) as text
                        if windowContentId is missing value and (my isExactly(${account_expr}, "") or my isExactly(foundText, ${prefix_expr} & ${account_expr})) then set windowContentId to foundText
                    end repeat
                    if windowContentId is not missing value then
                        set end of contentIds to windowContentId
                        set ${var_name} to contents of candidateWin
                        set ${id_var} to windowContentId
                    end if
                end repeat
EOF
}

# Wait up to timeout seconds for the one window that ducko_as_find_content_window finds, and stop with ambiguous_msg
# when it finds several. Emit it inside `tell process`.
# Args: prefix_expr account_expr timeout error_msg ambiguous_msg [var_name] [id_var]
ducko_as_await_content_window() {
    local prefix_expr="$1"
    local account_expr="$2"
    local timeout="$3"
    local error_msg="$4"
    local ambiguous_msg="$5"
    local var_name="${6:-targetWin}"
    local id_var="${7:-targetWinId}"
    cat << EOF
            set contentDeadline to (current date) + ${timeout}
            repeat
EOF
    ducko_as_find_content_window "$prefix_expr" "$account_expr" "$var_name" "$id_var"
    cat << EOF
                if (count of contentIds) > 1 then return "ERROR: ${ambiguous_msg}"
                if ${var_name} is not missing value then exit repeat
                if (current date) > contentDeadline then return "ERROR: ${error_msg}"
                delay 0.3
            end repeat
EOF
}

# Find a window by its scene id and raise it, then find it again and require it in front. Emit it inside `tell process`.
# Args: scene_id [error_msg] [var_name] [raise_delay]
ducko_as_raise_scene_window() {
    local scene_id="$1"
    local error_msg="${2:-window not found}"
    local var_name="${3:-targetWin}"
    local raise_delay="${4:-0.3}"
    ducko_as_find_scene_window "$scene_id" "$var_name"
    cat << EOF
            if ${var_name} is missing value then return "ERROR: ${error_msg}"
            perform action "AXRaise" of ${var_name}
            delay ${raise_delay}
EOF
    ducko_as_find_scene_window "$scene_id" "$var_name"
    echo "            if ${var_name} is missing value then return \"ERROR: ${error_msg}\""
    ducko_as_require_front_window "$var_name" "the ${scene_id} window"
}

# Wait up to 5 seconds for the Room Settings window of the room room_expr (an AppleScript expression), then up to 10
# seconds more for its settled content (room-settings-content), and raise it, requiring it in front.
# missing_msg is the error when no window shows. The window's content carries
# room-settings-window-{room-jid}|{account-jid}.
# The first lookup takes any account, and stops when the room has windows on several accounts.
# Every later lookup compares the whole identifier and finds the window again on each pass, since its title changes
# once the room has loaded.
# Sets the AppleScript variables settingsPrefix, settingsAccount, settingsWin and settingsId. Emit it inside
# `tell process`.
# Args: room_expr missing_msg
ducko_as_raise_room_settings() {
    local room_expr="$1"
    local missing_msg="$2"
    cat << EOF
            set settingsPrefix to "room-settings-window-" & ${room_expr} & "|"
$(ducko_as_await_content_window settingsPrefix '""' 5 "$missing_msg" "the room has a Room Settings window open on several accounts" settingsWin settingsId)
            set settingsAccount to my idSuffix(settingsPrefix, settingsId)
            set settledDeadline to (current date) + 10
            repeat
$(ducko_as_find_content_window settingsPrefix settingsAccount settingsWin settingsId)
                if settingsWin is missing value then return "ERROR: the Room Settings window closed"
                if (my findByAttr(settingsWin, "AXIdentifier", "room-settings-content", 0, 30)) is not missing value then exit repeat
                if (current date) > settledDeadline then return "ERROR: the Room Settings window did not finish loading"
                delay 0.3
            end repeat
            perform action "AXRaise" of settingsWin
            delay 0.3
$(ducko_as_find_content_window settingsPrefix settingsAccount settingsWin settingsId)
            if settingsWin is missing value then return "ERROR: the Room Settings window closed"
$(ducko_as_require_front_window settingsWin "the Room Settings window")
EOF
}

# Find an element by AXIdentifier within a window variable.
# The id_expr is an AppleScript expression: a quoted string like "\"foo\""
# or a variable name like targetId.
# Sets the AppleScript variable $var_name (default: targetElem).
# Args: id_expr window_var [error_msg] [var_name]
ducko_as_find_element_by_id() {
    local id_expr="$1"
    local window_var="${2:-targetWin}"
    local error_msg="${3:-element not found}"
    local var_name="${4:-targetElem}"
    cat << EOF
            set ${var_name} to my findByAttr(${window_var}, "AXIdentifier", ${id_expr}, 0, 30)
            if ${var_name} is missing value then return "ERROR: ${error_msg}"
EOF
}

# Wait up to timeout seconds for an element with the given AXIdentifier, searching the whole window, or only its
# sheets when scope is `sheets`. The id_expr is an AppleScript expression, as for ducko_as_find_element_by_id.
# A sheet lists its elements while it is still opening, and once open it gives the keyboard focus to its first text
# field. So with scope `sheets`, the wait looks again half a second after the element appears, and ends on the next
# look that finds it.
# A window found by its scene id is held by its title. For a window whose title can change during the wait, such as
# the chat window, pass scene_expr (an AppleScript expression such as '"chat"') to find the window again on each pass.
# window_var then holds the current window. Emit it inside `tell process` when passing scene_expr.
# Sets the AppleScript variable $var_name (default: targetElem).
# Args: id_expr window_var scope timeout error_msg [var_name] [scene_expr]
ducko_as_await_element() {
    local id_expr="$1"
    local window_var="$2"
    local scope="$3"
    local timeout="$4"
    local error_msg="$5"
    local var_name="${6:-targetElem}"
    local scene_expr="${7:-}"
    local lookup="my findByAttr(${window_var}, \"AXIdentifier\", ${id_expr}, 0, 30)"
    local found_step="if ${var_name} is not missing value then exit repeat"
    if [[ "$scope" == sheets ]]; then
        lookup="my findInSheets(${window_var}, ${id_expr})"
        found_step="if ${var_name} is not missing value then
                    if elementSettled then exit repeat
                    set elementSettled to true
                    delay 0.5
                else"
    fi
    echo "            set elementDeadline to (current date) + ${timeout}"
    [[ "$scope" == sheets ]] && echo "            set elementSettled to false"
    cat << EOF
            repeat
EOF
    if [[ -n "$scene_expr" ]]; then
        ducko_as_find_scene_window_expr "$scene_expr" "$window_var"
        cat << EOF
                set ${var_name} to missing value
                if ${window_var} is not missing value then set ${var_name} to ${lookup}
EOF
    else
        echo "                set ${var_name} to ${lookup}"
    fi
    cat << EOF
                ${found_step}
                if (current date) > elementDeadline then return "ERROR: ${error_msg}"
                delay 0.3
EOF
    [[ "$scope" == sheets ]] && echo "                end if"
    echo "            end repeat"
}

# Click an element found by AXIdentifier. Combines find + click.
# Args: id_expr window_var [error_msg]
ducko_as_click_element_by_id() {
    local id_expr="$1"
    local window_var="${2:-targetWin}"
    local error_msg="${3:-button not found}"
    ducko_as_find_element_by_id "$id_expr" "$window_var" "$error_msg" "clickTarget"
    echo "            click clickTarget"
}

# Type a value into a text field found by AXIdentifier, replacing its contents.
# Keystrokes, unlike `set value`, reach the SwiftUI binding.
# The value_expr is an AppleScript expression, such as a variable name.
# Args: id_expr window_var value_expr [error_msg]
ducko_as_fill_field_by_id() {
    local id_expr="$1"
    local window_var="${2:-targetWin}"
    local value_expr="$3"
    local error_msg="${4:-field not found}"
    ducko_as_find_element_by_id "$id_expr" "$window_var" "$error_msg" "fillTarget"
    ducko_as_fill_element "fillTarget" "$value_expr"
}

# Give a text field element the keyboard focus, or stop when it does not take it within 2 seconds, which would send
# the keystrokes that follow elsewhere. A field of a sheet that has just opened can take it only after the sheet has
# settled.
# Args: element_var
ducko_as_focus_element() {
    local element_var="$1"
    cat << EOF
            set focused of ${element_var} to true
            set focusDeadline to (current date) + 2
            repeat
                delay 0.2
                if (focused of ${element_var}) is true then exit repeat
                if (current date) > focusDeadline then return "ERROR: the field did not take the keyboard focus"
                set focused of ${element_var} to true
            end repeat
EOF
}

# Type a value into a text field element after giving it the focus (ducko_as_focus_element), replacing its contents,
# or clear it for an empty value.
# Args: element_var value_expr
ducko_as_fill_element() {
    local element_var="$1"
    local value_expr="$2"
    cat << EOF
$(ducko_as_focus_element "$element_var")
            keystroke "a" using command down
            delay 0.1
            if ${value_expr} is "" then
                key code 51
            else
                keystroke ${value_expr}
            end if
            delay 0.3
EOF
}

# Paste a value into a text field element after giving it the focus (ducko_as_focus_element), replacing its contents and
# the clipboard. For text a keystroke changes, such as a character the keyboard layout lacks, which it types as "a".
# Args: element_var value_expr
ducko_as_paste_into_element() {
    local element_var="$1"
    local value_expr="$2"
    cat << EOF
$(ducko_as_focus_element "$element_var")
            set the clipboard to ${value_expr}
            keystroke "a" using command down
            keystroke "v" using command down
EOF
}

# Set the AppleScript variable accountItem to the item of the open menu menu_expr that matches account_expr, as
# accountMenuItem matches. An unknown or ambiguous account stops the script with an error naming place, such as
# "picker", after closing the menu with Escape. With submenus_only `true`, only items that open a submenu match.
# Args: menu_expr account_expr place [submenus_only]
ducko_as_resolve_account_item() {
    local menu_expr="$1"
    local account_expr="$2"
    local place="$3"
    local submenus_only="${4:-false}"
    cat << EOF
                set accountItem to my accountMenuItem(${menu_expr}, ${account_expr}, ${submenus_only})
                if class of accountItem is text then
                    key code 53
                    if accountItem = "none" then return "ERROR: account not in the ${place}: " & ${account_expr}
                    return "ERROR: several accounts in the ${place} match " & ${account_expr} & "; pass a label only one account shows"
                end if
EOF
}

# Select an account in a sheet's account picker when account_expr (an AppleScript expression) is not empty. The
# picker is present only when more than one account is enabled; with one account, pass "" and the sheet acts for it.
# Rows match as in accountMenuItem. An unknown or ambiguous account closes the menu again and stops the script.
# Args: id_expr window_var account_expr
ducko_as_pick_account() {
    local id_expr="$1"
    local window_var="$2"
    local account_expr="$3"
    cat << EOF
            if ${account_expr} is not "" then
$(ducko_as_find_element_by_id "$id_expr" "$window_var" "account picker not found" "accountPicker")
                click accountPicker
                delay 0.3
$(ducko_as_resolve_account_item "menu 1 of accountPicker" "$account_expr" "picker")
                click accountItem
                delay 0.2
            end if
EOF
}

# Choose the item of a Group pop-up whose title is item_expr (an AppleScript expression), such as a group name, None or
# New Group…. A missing item closes the menu again and stops the script. The groups sit between None and New Group…,
# which ends the menu, and Multiple Groups comes before None.
# Unless builtin_expr (an AppleScript boolean expression) is true, the caller asks for a real group. A title that
# matches only a built-in item (None, Multiple Groups or New Group…) then stops the script as a missing group. A group
# named like a built-in item makes the title match twice, which stops it too. With builtin_expr true, the built-in item
# is picked.
# Args: id_expr window_var item_expr [builtin_expr]
ducko_as_pick_group() {
    local id_expr="$1"
    local window_var="$2"
    local item_expr="$3"
    local builtin_expr="${4:-false}"
    cat << EOF
$(ducko_as_find_element_by_id "$id_expr" "$window_var" "group picker not found" "groupPicker")
                click groupPicker
                delay 0.3
                -- The names are read in one request and compared exactly (isExactly). A separator has no name.
                set groupIndexes to {}
                set realGroupIndexes to {}
                set noneIndex to 0
                try
                    set groupItemNames to name of menu items of menu 1 of groupPicker
                    repeat with itemIndex from 1 to count of groupItemNames
                        set groupItemName to item itemIndex of groupItemNames
                        if groupItemName is not missing value then
                            if noneIndex is 0 and my isExactly(groupItemName as text, "None") then set noneIndex to itemIndex
                            if my isExactly(groupItemName as text, ${item_expr}) then
                                set end of groupIndexes to itemIndex
                                if noneIndex is not 0 and itemIndex > noneIndex and itemIndex < (count of groupItemNames) then set end of realGroupIndexes to itemIndex
                            end if
                        end if
                    end repeat
                end try
                if (count of groupIndexes) is 0 then
                    key code 53
                    return "ERROR: the Group pop-up has no item " & ${item_expr}
                end if
                if (count of realGroupIndexes) is 0 and not (${builtin_expr}) then
                    key code 53
                    return "ERROR: the Group pop-up has no group named " & ${item_expr}
                end if
                set groupIndex to item 1 of groupIndexes
                if (count of groupIndexes) > 1 then
                    if not (${builtin_expr}) then
                        key code 53
                        return "ERROR: the Group pop-up has more than one item named " & ${item_expr} & ": a group and the built-in item"
                    end if
                    if my isExactly(${item_expr}, "New Group…") then set groupIndex to item -1 of groupIndexes
                end if
                click menu item groupIndex of menu 1 of groupPicker
                delay 0.3
EOF
}

# Choose the item of a pop-up button, such as a SwiftUI menu Picker, whose title is exactly item_expr (an AppleScript
# expression), compared code point by code point (isExactly). A pressed pop-up item can stay highlighted without
# committing the choice, so the item is picked with AXPick where it offers that action. A missing or disabled item
# closes the menu again and stops the script. what names the pop-up in the errors, such as "role". When what is given,
# the script then waits up to 2 seconds for the pop-up to show the item, or for done_expr (an AppleScript condition,
# false by default) to hold, as when the item removes the pop-up's row. Without what, as for an item that runs an action
# instead of becoming the pop-up's value, the caller checks the outcome.
# Args: id_expr window_var item_expr [what [done_expr]]
ducko_as_pick_popup_item() {
    local id_expr="$1"
    local window_var="$2"
    local item_expr="$3"
    local what="${4:-}"
    local done_expr="${5:-false}"
    local label="the pop-up"
    [[ -n "$what" ]] && label="the ${what} pop-up"
    cat << EOF
$(ducko_as_find_element_by_id "$id_expr" "$window_var" "${label} not found" "popUp")
            click popUp
            delay 0.3
            set popUpItem to missing value
            try
                repeat with candidateItem in (menu items of menu 1 of popUp)
                    set candidateName to missing value
                    try
                        set candidateName to name of candidateItem
                    end try
                    if my isExactly(candidateName, ${item_expr}) then
                        set popUpItem to contents of candidateItem
                        exit repeat
                    end if
                end repeat
            end try
            if popUpItem is missing value then
                key code 53
                return "ERROR: ${label} has no item " & ${item_expr}
            end if
            if not (enabled of popUpItem) then
                key code 53
                return "ERROR: " & ${item_expr} & " cannot be chosen in ${label}"
            end if
            if "AXPick" is in (name of actions of popUpItem) then
                try
                    perform action "AXPick" of popUpItem
                end try
            else
                click popUpItem
            end if
EOF
    if [[ -z "$what" ]]; then
        echo "            delay 0.3"
        return
    fi
    cat << EOF
            set popUpDeadline to (current date) + 2
            repeat
                delay 0.2
                set popUpValue to ""
                try
                    set popUpValue to value of popUp
                end try
                if my isExactly(popUpValue, ${item_expr}) then exit repeat
                if ${done_expr} then exit repeat
                if (current date) > popUpDeadline then return "ERROR: ${label} does not show " & ${item_expr}
            end repeat
EOF
}

# Set profileWin to the front window and require it to be the My Profile window of the account whose JID the
# AppleScript variable accountJid holds. Emit it inside `tell process`.
ducko_as_require_profile_window() {
    cat << EOF
            set profileWin to window 1
            if (my countOf("profile-window|" & accountJid, my collectIdentifiers(profileWin, "profile-window|", 0, 4))) is 0 then return "ERROR: the My Profile window for " & accountJid & " is not in front"
$(ducko_as_require_front_window "profileWin" "the My Profile window")
EOF
}

# Wait until the profile in profileWin has loaded, which enables the button with the given identifier, and set
# loadedButton to it. A load error ends the wait with that error. Emit it inside `tell process`.
# Args: button_id_expr
ducko_as_await_profile_loaded() {
    local id_expr="$1"
    cat << EOF
            set loadDeadline to (current date) + 30
            repeat
                set loadedButton to my findByAttr(profileWin, "AXIdentifier", ${id_expr}, 0, 30)
                if loadedButton is not missing value then
                    if enabled of loadedButton then exit repeat
                end if
                set loadError to my findByAttr(profileWin, "AXIdentifier", "profile-error", 0, 30)
                if loadError is not missing value then return "ERROR: " & (value of loadError)
                if (current date) > loadDeadline then return "ERROR: the profile did not load"
                delay 0.5
            end repeat
EOF
}

# Wait up to 2 seconds until a text field element holds exactly the typed value, compared code point by code point
# (isExactly), so a field holding text AppleScript merely equates with it, such as katakana for typed hiragana, does
# not count. Not for secure fields, whose value is hidden.
# Args: element_var value_expr
ducko_as_await_field_value() {
    local element_var="$1"
    local value_expr="$2"
    cat << EOF
            set fieldDeadline to (current date) + 2
            repeat
                set fieldValue to ""
                try
                    set fieldValue to value of ${element_var}
                end try
                if fieldValue is missing value then set fieldValue to ""
                if my isExactly(fieldValue, ${value_expr}) then exit repeat
                if (current date) > fieldDeadline then return "ERROR: the field does not hold the typed text"
                delay 0.2
            end repeat
EOF
}

# Expand the collapsible Form section whose header carries header_id_expr, such as the Accounts detail's Advanced,
# leaving an expanded one as it is. The section's disclosure triangle tells its state. A section without one toggles
# from its header, and probe_id_expr, an element that only the expanded section shows, then tells its state. The
# probe also confirms the expansion either way. With '""' for the probe, a section without a triangle is toggled
# whatever its state. Emit it inside `tell process`.
# Args: header_id_expr window_var what [probe_id_expr]
ducko_as_expand_section() {
    local header_id_expr="$1"
    local window_var="$2"
    local what="$3"
    local probe_id_expr="${4:-\"\"}"
    cat << EOF
$(ducko_as_find_element_by_id "$header_id_expr" "$window_var" "the ${what} section not found" "sectionHeader")
            set sectionToggle to my sectionDisclosure(sectionHeader)
            if sectionToggle is missing value then
                if ${probe_id_expr} is "" or (my findByAttr(${window_var}, "AXIdentifier", ${probe_id_expr}, 0, 30)) is missing value then click sectionHeader
            else if not (my isDisclosed(sectionToggle)) then
                click sectionToggle
                set sectionDeadline to (current date) + 2
                repeat until my isDisclosed(sectionToggle)
                    if (current date) > sectionDeadline then return "ERROR: the ${what} section did not expand"
                    delay 0.2
                end repeat
            end if
            delay 0.3
            if ${probe_id_expr} is not "" then
$(ducko_as_await_element "$probe_id_expr" "$window_var" window 3 "the ${what} section did not expand" sectionProbe)
            end if
EOF
}

# Wait for a sheet to close after its submit. Returns the sheet's error text when it shows one, and open_msg when the
# sheet is still open after the timeout. Falls through once the sheet's field is gone. The window is found by its
# scene id again on each pass, and a window that cannot be found is an error, not a closed sheet.
# Emit it inside `tell process`. field_id_expr and error_id_expr are AppleScript expressions, such as '"profile-error"'.
# Args: window_var scene_id field_id_expr error_id_expr timeout open_msg
ducko_as_await_sheet_closed() {
    local window_var="$1"
    local scene_id="$2"
    local field_id_expr="$3"
    local error_id_expr="$4"
    local timeout="$5"
    local open_msg="$6"
    cat << EOF
            set sheetDeadline to (current date) + ${timeout}
            repeat
                delay 0.5
EOF
    ducko_as_find_scene_window "$scene_id" "$window_var"
    cat << EOF
                if ${window_var} is missing value then return "ERROR: the ${scene_id} window is gone"
                set sheetError to my findInSheets(${window_var}, ${error_id_expr})
                if sheetError is not missing value then
                    set sheetErrorText to "the sheet shows an error"
                    try
                        set sheetErrorText to (value of sheetError) as text
                    end try
                    return "ERROR: " & sheetErrorText
                end if
                if (my findInSheets(${window_var}, ${field_id_expr})) is missing value then exit repeat
                if (current date) > sheetDeadline then return "ERROR: ${open_msg}"
            end repeat
EOF
}

# Return a description of the Join Room sheet that a button of the room's banner opened: the room and nickname it filled
# in, whether the room field is fixed, and whether the sheet lists rooms. Returns missing_result when no sheet opens
# within 3 seconds.
# Args: window_var missing_result
ducko_as_return_join_sheet() {
    local window_var="$1"
    local missing_result="$2"
    cat << EOF
            set sheetDeadline to (current date) + 3
            repeat
                set nicknameField to my findInSheets(${window_var}, "room-nickname-field")
                if nicknameField is not missing value then exit repeat
                if (current date) > sheetDeadline then return "${missing_result}"
                delay 0.3
            end repeat
            set roomField to my findInSheets(${window_var}, "room-jid-field")
            set roomShown to "none"
            set roomFixed to "no"
            if roomField is not missing value then
                set roomShown to (value of roomField as text)
                if not (enabled of roomField) then set roomFixed to "yes"
            end if
            set roomList to "no"
            if (my findInSheets(${window_var}, "room-directory-list")) is not missing value then set roomList to "yes"
            return "Join Room sheet open, room: " & roomShown & ", nickname: " & (value of nicknameField as text) & ", room fixed: " & roomFixed & ", room list: " & roomList
EOF
}

# Wait for a window to close after its submit. Returns the window's error text when it shows one, and open_msg when
# the window is still open after the timeout. Falls through once the window is gone, which is looked up again on each
# pass. Emit it inside `tell process`. error_id_expr is an AppleScript expression, such as '"add-contact-error"'.
# The window is the one whose scene id is window. With "content" as the fifth argument, it is instead the window that
# ducko_as_find_content_window finds for the prefix expression window and the account expression account_expr, such
# as a room's Invite window.
# Args: window error_id_expr timeout open_msg [content account_expr]
ducko_as_await_window_closed() {
    local window="$1"
    local error_id_expr="$2"
    local timeout="$3"
    local open_msg="$4"
    local lookup="${5:-scene}"
    local account_expr='""'
    [[ $# -ge 6 ]] && account_expr="$6"
    cat << EOF
            set closeDeadline to (current date) + ${timeout}
            repeat
                delay 0.5
EOF
    if [[ "$lookup" == content ]]; then
        ducko_as_find_content_window "$window" "$account_expr" "closingWin" "closingWinId"
    else
        ducko_as_find_scene_window "$window" "closingWin"
    fi
    cat << EOF
                if closingWin is missing value then exit repeat
                set windowError to my findByAttr(closingWin, "AXIdentifier", ${error_id_expr}, 0, 30)
                if windowError is not missing value then
                    set windowErrorText to "the window shows an error"
                    try
                        set windowErrorText to (value of windowError) as text
                    end try
                    return "ERROR: " & windowErrorText
                end if
                if (current date) > closeDeadline then return "ERROR: ${open_msg}"
            end repeat
EOF
}

# Find a message by text content within a window variable.
# Searches AXStaticText elements, scoped to the transcript (message-list) when
# present to bound the walk. If search_text_var is empty, selects the last
# message; otherwise the first message whose text contains search_text_var.
# Takes the bubble around the text, since a bubble that holds more than text,
# such as reactions, keeps its texts apart and has the message's menu itself.
# Sets the AppleScript variable $var_name (default: targetElem), and bubbleId to
# the bubble's identifier, or to missing value when the text is in no bubble.
# Args: search_text_var [window_var] [error_msg] [var_name]
ducko_as_find_message_by_text() {
    local search_text_var="$1"
    local window_var="${2:-chatWin}"
    local error_msg="${3:-no matching message found}"
    local var_name="${4:-targetElem}"
    cat << EOF
            set msgRoot to my findByAttr(${window_var}, "AXIdentifier", "message-list", 0, 30)
            if msgRoot is missing value then set msgRoot to ${window_var}
            set msgTexts to my messageTextsContaining(msgRoot, ${search_text_var})
            if (count of msgTexts) is 0 then return "ERROR: ${error_msg}"
            if ${search_text_var} is "" then
                set ${var_name} to item -1 of msgTexts
            else
                set ${var_name} to item 1 of msgTexts
            end if
            set bubbleId to my bubbleIdAround(${var_name})
            if bubbleId is not missing value then
$(ducko_as_find_element_by_id bubbleId msgRoot "$error_msg" "$var_name")
            end if
EOF
}

# Open an element's menu (a right-click context menu or a SwiftUI `Menu`
# pull-down) and select a named menu item. AXShowMenu returns success without
# opening the menu on a control that does not advertise it, such as a `Menu`
# inside a grouped `Form`.
# The transient SwiftUI menu may render at process level (a sibling of the
# windows) or under the window, so search the process's menus first, then fall
# back to walking the window subtree. A missing or greyed-out item keys Escape
# while the app is still frontmost, so the open menu can't swallow later
# scripts' input.
# With the default on_success, `return`, the snippet ends the run handler with
# "ok" right after the click, so no step written after it runs. Pass any other
# value, such as `continue`, to go on after the click.
# With scope `direct`, both the lookup in the open menus and the fallback in the
# window search only the menu's own items, not its submenus'. A contact row's
# menu holds group submenus whose items are named after the account's groups, so
# a command missing from the menu, such as Unpin on an unpinned contact, could
# otherwise pick a group named like it.
# Args: menu_item_name source_var [window_var] [error_msg] [on_success] [scope]
ducko_as_click_context_menu_item() {
    local menu_item_name="$1"
    local source_var="${2:-targetElem}"
    local window_var="${3:-targetWin}"
    local error_msg="${4:-${menu_item_name} menu item not found}"
    local on_success="${5:-return}"
    local scope="${6:-}"
    local lookup="my findByRoleAndName(m, \"AXMenuItem\", \"${menu_item_name}\", 0, 8)"
    [[ "$scope" == direct ]] && lookup="my findMenuItemByName(m, \"${menu_item_name}\")"
    cat << EOF
            if "AXShowMenu" is in (name of actions of ${source_var}) then
                perform action "AXShowMenu" of ${source_var}
            else
                perform action "AXPress" of ${source_var}
            end if
            delay 0.5
            set menuItem to missing value
            repeat with m in menus
                set menuItem to ${lookup}
                if menuItem is not missing value then exit repeat
            end repeat
EOF
    local fallback="my findByRoleAndName(${window_var}, \"AXMenuItem\", \"${menu_item_name}\", 0, 30)"
    [[ "$scope" == direct ]] && fallback="my findTopMenuItemInWindow(${window_var}, \"${menu_item_name}\")"
    echo "            if menuItem is missing value then set menuItem to ${fallback}"
    cat << EOF
            if menuItem is missing value then
                if frontmost then key code 53
                return "ERROR: ${error_msg}"
            end if
            -- A click on a greyed-out item does nothing and reports no error.
            if not (enabled of menuItem) then
                if frontmost then key code 53
                return "ERROR: ${error_msg}"
            end if
            click menuItem
EOF
    if [[ "$on_success" == return ]]; then
        echo '            return "ok"'
    fi
}

# Select an account in Preferences > Accounts. The account_expr is an
# AppleScript expression for its JID, such as a variable name, or "" for the
# first account. Emit it inside `tell application "System Events"`, not inside
# `tell process`.
# Sets the AppleScript variable prefsWin to the Preferences window.
# Args: [account_expr]
ducko_as_select_account_row() {
    local account_expr="${1:-\"\"}"
    cat << EOF
            set prefsWin to missing value
            repeat with win in (windows of process "DuckoUITest")
                set acctRow to my findAccountRow(win, ${account_expr}, 0, 30)
                if acctRow is not missing value then
                    set prefsWin to contents of win
                    exit repeat
                end if
            end repeat
            if prefsWin is missing value then return "ERROR: account row not found"
$(ducko_as_select_table_row acctRow "could not select the account row")
            delay 0.4
EOF
}

# Select an account in Preferences > Accounts and press a control of its detail by identifier, such as
# account-blocked-manage-button. A greyed-out control stops the script, as Manage… and Change Password… are while the
# account is not connected. account_expr is as for ducko_as_select_account_row. Emit it inside
# `tell application "System Events"`, not inside `tell process`.
# Sets the AppleScript variable prefsWin to the Preferences window.
# Args: id_expr account_expr what
ducko_as_click_account_control() {
    local id_expr="$1"
    local account_expr="$2"
    local what="$3"
    ducko_as_select_account_row "$account_expr"
    cat << EOF
            set accountControl to my findByAttr(prefsWin, "AXIdentifier", ${id_expr}, 0, 30)
            if accountControl is missing value then return "ERROR: ${what} not found"
            if not (enabled of accountControl) then return "ERROR: ${what} is disabled; is the account connected?"
            click accountControl
EOF
}

# Wait up to 10 seconds for the Server contact row of the Accounts detail in window_var to finish loading, and set
# var_name to its text as System Events reads it. System Events reads a web, mail, or xmpp: address that is a link as
# "link", so read such a row with ducko_server_contact_text afterwards. Sets var_name to missing value when the detail
# shows no such row, as while the account is not connected.
# Args: window_var var_name
ducko_as_read_server_contact() {
    local window_var="$1"
    local var_name="$2"
    cat << EOF
            set contactDeadline to (current date) + 10
            repeat
                set ${var_name} to my rowValue(${window_var}, "Server contact", {"Advanced"})
                if ${var_name} is missing value or ${var_name} is not "" then exit repeat
                if (current date) > contactDeadline then return "ERROR: the Server contact row did not finish loading"
                delay 0.5
            end repeat
EOF
}

# Select the table row enclosing an element. A System Events `click` on a
# combined SwiftUI row element is an AX press, which does not change the
# NSTableView selection. Walk up to the AXRow and set it selected instead.
# Args: element_var [error_msg]
ducko_as_select_table_row() {
    local element_var="${1:-targetElem}"
    local error_msg="${2:-table row not found}"
    cat << EOF
            set rowElem to ${element_var}
            try
                repeat until (role of rowElem) is "AXRow"
                    set rowElem to value of attribute "AXParent" of rowElem
                end repeat
                set value of attribute "AXSelected" of rowElem to true
            on error
                return "ERROR: ${error_msg}"
            end try
            delay 0.3
            if (value of attribute "AXSelected" of rowElem) is not true then return "ERROR: ${error_msg}"
EOF
}

# Click a button by its label (title, or AXDescription when untitled) anywhere
# in a window, including its attached sheets (e.g. a confirmation dialog's
# destructive button).
# Args: button_label window_var [error_msg]
ducko_as_click_button_by_label() {
    local button_label="$1"
    local window_var="${2:-targetWin}"
    local error_msg="${3:-${button_label} button not found}"
    cat << EOF
            delay 0.5
            set labeledButton to my findButtonByLabel(${window_var}, "${button_label}", 0, 30)
            if labeledButton is missing value then return "ERROR: ${error_msg}"
            click labeledButton
EOF
}

# Press a button of the confirmation dialog that the step before opened in a window. Only the dialog is searched, so a
# window button with the same label cannot match.
# Stops with "{what} confirmation did not appear" when the window shows no dialog, and with "{what} confirmation
# button not found" when the dialog has no such button.
# Args: window_var button_label what
ducko_as_confirm_in_dialog() {
    local window_var="$1"
    local button_label="$2"
    local what="$3"
    cat << EOF
                delay 0.5
                if (count of sheets of ${window_var}) is 0 then return "ERROR: ${what} confirmation did not appear"
                set confirmSheet to sheet 1 of ${window_var}
$(ducko_as_click_button_by_label "$button_label" confirmSheet "${what} confirmation button not found")
EOF
}

# Stop with the text of a roster notice (notice_id_expr, an AppleScript expression such as '"roster-notice"') when the
# window shows one, or with fallback_msg when its text cannot be read. Emit it inside a polling loop that waits for an
# action's outcome, so a failure the app reports ends the wait.
# Args: window_var notice_id_expr fallback_msg
ducko_as_return_notice() {
    local window_var="$1"
    local notice_id_expr="$2"
    local fallback_msg="$3"
    cat << EOF
                set noticeElem to my findByAttr(${window_var}, "AXIdentifier", ${notice_id_expr}, 0, 30)
                if noticeElem is not missing value then
                    set noticeMessage to "${fallback_msg}"
                    try
                        set noticeMessage to (value of item 1 of (my collectStaticTexts(noticeElem, 0, 5))) as text
                    end try
                    return "ERROR: " & noticeMessage
                end if
EOF
}

# Wait for a Connect or Register press in the Welcome window or its registration sheet to settle. Returns "ok" once
# the window has closed, since the account is then signed in, or the error the window shows. With form_shown_result,
# returns that once the sheet shows the server's registration form. Without it, also returns the error the sheet
# shows, such as the server's refusal. Returns fail_msg when none of these happens within 30 seconds.
# Args: proc_var window_var [form_shown_result] [fail_msg]
ducko_as_await_welcome_outcome() {
    local proc_var="$1"
    local window_var="$2"
    local form_shown_result="${3:-}"
    local fail_msg="${4:-the registration did not finish}"
    cat << EOF
        set deadline to (current date) + 30
        repeat until (current date) > deadline
            delay 0.5
            if not (exists window "Welcome" of ${proc_var}) then return "ok"
            set errorText to my findByAttr(${window_var}, "AXIdentifier", "setup-error", 0, 30)
            if errorText is not missing value then return "ERROR: " & (value of errorText)
EOF
    if [[ -n "$form_shown_result" ]]; then
        echo "            if (my findByAttr(${window_var}, \"AXIdentifier\", \"register-server-form\", 0, 30)) is not missing value then return \"${form_shown_result}\""
    else
        echo "            set formError to my findInSheets(${window_var}, \"register-server-form-error\")"
        echo "            if formError is not missing value then return \"ERROR: \" & (value of formError)"
    fi
    cat << EOF
        end repeat
        return "ERROR: ${fail_msg}"
EOF
}

# --- Bash utility functions ---

# Stop unless this runs in a VM (the Lume VM) or DUCKO_UI_HOST=1 says the user asked for a run on this Mac.
# On the Mac the scripts bring windows to the front and type into whatever app is frontmost.
ducko_require_vm_or_host_opt_in() {
    if [[ "${DUCKO_UI_HOST:-}" == 1 || "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" == 1 ]]; then
        return
    fi
    echo "ERROR: ducko-ui scripts run in the Lume VM (zsh Skills/lume-vm/scripts/vm.sh ui <script>). Set DUCKO_UI_HOST=1 only when the user asked for a run on this Mac." >&2
    exit 1
}

# Stop unless this runs in a VM (the Lume VM), whatever DUCKO_UI_HOST says, for a script that writes the current
# user's real data folders or changes a setting of the user's Mac.
ducko_require_vm() {
    if [[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" == 1 ]]; then
        return
    fi
    echo "ERROR: this script changes the current user's real data or settings, so it runs only in the Lume VM (zsh Skills/lume-vm/scripts/vm.sh ui <script>), even with DUCKO_UI_HOST=1." >&2
    exit 1
}

# Print the text without surrounding whitespace and line breaks, as the app trims a typed status message or topic.
# The C locale would leave whitespace beyond ASCII, such as a no-break space, in place, and no locale counts U+0085
# and U+200B, which the app trims too.
# Args: text
ducko_trim() {
    local LC_ALL=en_US.UTF-8
    local text="$1"
    local spaces=$'[:space:]\xc2\x85\xe2\x80\x8b'
    text="${text#"${text%%[!$spaces]*}"}"
    printf '%s' "${text%"${text##*[!$spaces]}"}"
}

# Print the text on one line, each run of whitespace as one space and none at either end, as the app shows a name.
# The whitespace beyond ASCII is spelled out in UTF-8, since bash 3.2 tells it only in some locales.
# Args: text
ducko_one_line() {
    local text="$1"
    local space
    local spaces=(
        $'\t' $'\n' $'\v' $'\f' $'\r' $'\xc2\x85' $'\xc2\xa0' $'\xe1\x9a\x80' $'\xe2\x80\x80' $'\xe2\x80\x81'
        $'\xe2\x80\x82' $'\xe2\x80\x83' $'\xe2\x80\x84' $'\xe2\x80\x85' $'\xe2\x80\x86' $'\xe2\x80\x87'
        $'\xe2\x80\x88' $'\xe2\x80\x89' $'\xe2\x80\x8a' $'\xe2\x80\xa8' $'\xe2\x80\xa9' $'\xe2\x80\xaf'
        $'\xe2\x81\x9f' $'\xe3\x80\x80'
    )
    for space in "${spaces[@]}"; do
        text="${text//"$space"/ }"
    done
    while [[ "$text" == *"  "* ]]; do
        text="${text//  / }"
    done
    ducko_trim "$text"
}

# Print the status menu label for a status key (available, away, xa, dnd, offline), or fail for any other key.
# Args: status
ducko_status_label() {
    case "$1" in
        available) echo "Available" ;;
        away)      echo "Away" ;;
        xa)        echo "Extended Away" ;;
        dnd)       echo "Do Not Disturb" ;;
        offline)   echo "Offline" ;;
        *)         echo "ERROR: unknown status: $1" >&2; return 1 ;;
    esac
}

# Print this checkout's root, with symlinks resolved so it matches a running copy's command line.
ducko_repo_root() {
    (cd "$(dirname "${BASH_SOURCE[0]}")" && cd "$(pwd -P)/../../.." && pwd)
}

# Print the bundle path of this checkout's DuckoUITest copy.
ducko_copy_path() {
    echo "$(ducko_repo_root)/.build/ducko-ui/DuckoUITest.app"
}

# Print the PID of the test copy: DUCKO_PID when set, else the single running DuckoUITest.
ducko_app_pid() {
    local pid="${DUCKO_PID:-}"
    if [[ -z "$pid" ]]; then
        pid=$(pgrep -x DuckoUITest || true)
    fi
    if [[ ! "$pid" =~ ^[0-9]+$ ]]; then
        echo "ERROR: expected one DuckoUITest process; set DUCKO_PID to the instance to drive" >&2
        exit 1
    fi
    echo "$pid"
}

# Refuse destructive automation while more than one DuckoUITest runs, for example copies from two checkouts:
# `process "DuckoUITest"` resolves to an arbitrary one of them.
ducko_require_single_app() {
    local pids
    pids=$(pgrep -x DuckoUITest || true)
    # pgrep prints one PID per line, so a newline means more than one instance.
    if [[ "$pids" == *$'\n'* ]]; then
        echo "ERROR: more than one DuckoUITest process is running; quit all but the one to drive" >&2
        exit 1
    fi
}

# Fill the Open panel a script just opened with a path and wait for it to close. Stops with the AppleScript result
# when opening the panel failed, and with the panel helper's error otherwise.
# Args: result path
ducko_fill_open_panel() {
    local result="$1"
    local path="$2"
    local pid
    if [[ "$result" != ok ]]; then
        echo "$result" >&2
        exit 1
    fi
    pid=$(ducko_app_pid) || exit 1
    swift "$(dirname "${BASH_SOURCE[0]}")/ducko-file-panel.swift" "$pid" "$path" || exit 1
}

# Print the text of the Server contact row in the Accounts detail of Preferences, which must show and have loaded. System
# Events reads the row's link as its role name, "link", on macOS 27, so this reads the row through ducko-row-value.swift.
ducko_server_contact_text() {
    local pid
    local text
    pid=$(ducko_app_pid) || exit 1
    text=$(swift "$(dirname "${BASH_SOURCE[0]}")/ducko-row-value.swift" "$pid" preferences-window "Server contact") || exit 1
    if [[ -z "$text" ]]; then
        echo "ERROR: the Server contact row shows no text" >&2
        exit 1
    fi
    echo "$text"
}

# Standard result handler. Prints success message or error and exits.
# Args: result success_msg
ducko_check_result() {
    local result="$1"
    local success_msg="$2"
    if [[ "$result" == ok ]]; then
        echo "$success_msg"
    else
        echo "$result" >&2
        exit 1
    fi
}
