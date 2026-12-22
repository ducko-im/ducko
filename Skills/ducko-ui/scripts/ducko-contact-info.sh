#!/bin/bash
# Open the Contact Info (Get Info) window for a contact and optionally act on it.
# Usage: ducko-contact-info.sh [--account ACCOUNT_JID] <JID> [block|remove|share-status|ask-to-see|edit NAME [GROUP]]
#   No action:    open Get Info via the contact's context menu and wait for its window (for screenshot / field reading)
#   block:        click Block and confirm it in the dialog, or click Unblock, which acts at once, and wait until the
#                 button reads the other way, which happens once the server confirms
#   remove:       click Remove from Contacts, confirm, and wait until the window no longer shows the contact's In Your
#                 Contacts section or its Remove button
#   share-status: click Share My Status and wait until the Status row says they see your status, or the line under it
#                 says they can see it as soon as they ask. When that line showed before the click, the contact has also
#                 asked, and the click approves the request, so only the Status row counts
#   ask-to-see:   click Ask to See Their Status and wait until the Status row says you see their status, or the line
#                 under it says your request is waiting
#                 For both, when the window showed that outcome before the click, the button must also go away
#   edit:         click Edit…, type NAME, pick GROUP in the Group pop-up when given (an existing group, or None for no
#                 group), click Done and wait until editing ends, the contact is still in your contacts, the Name row
#                 shows NAME on one line, as the app shows a name that holds a line break, and the Group row shows GROUP
#                 when given, which happens once the server confirms. A NAME that is empty once trimmed saves no name.
#                 A NAME that holds a line break or other whitespace the row shows differently is pasted, which replaces
#                 the clipboard. Prosody returns a line feed as a space, which the app reports as a failure, so use
#                 U+2028 for a line break there. A group named New Group… stops the script, since its name matches the
#                 built-in item too, and a group named None cannot be picked
#   --account:    the account whose contact to open, needed only when the JID is in the contacts of several accounts.
#                 Their rows then carry the account in their identifier (contact-row-{jid}|{account-jid}).
# The JID and the account are matched exactly. The actions refuse while the window already shows a notice, and fail
# with the notice the window shows when the app reports a failure. The outcome is read from the window found again on
# each look, so a window that closes fails.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-contact-info.sh [--account ACCOUNT_JID] <JID> [block|remove|share-status|ask-to-see|edit NAME [GROUP]]"
ACCOUNT=""
if [[ "${1:-}" == --account ]]; then
    ACCOUNT="${2:?$USAGE}"
    shift 2
fi
if [[ $# -lt 1 ]]; then
    echo "$USAGE" >&2
    exit 1
fi

JID="$1"
ACTION="${2:-__none__}"
NAME=""
GROUP=""
case "$ACTION" in
    __none__)     BUTTON_ID="" ;;
    block)        BUTTON_ID="contact-info-block" ;;
    remove)       BUTTON_ID="contact-info-remove" ;;
    share-status) BUTTON_ID="contact-info-share-status" ;;
    ask-to-see)   BUTTON_ID="contact-info-ask-to-see" ;;
    edit)         BUTTON_ID="contact-info-edit" ;;
    *)            echo "$USAGE" >&2; exit 1 ;;
esac
if [[ "$ACTION" == edit ]]; then
    if [[ $# -lt 3 || $# -gt 4 ]]; then
        echo "$USAGE" >&2
        exit 1
    fi
    NAME="$3"
    GROUP="${4:-}"
elif [[ $# -gt 2 ]]; then
    echo "$USAGE" >&2
    exit 1
fi

if [[ "$ACTION" == "remove" || "$ACTION" == "block" ]]; then
    ducko_require_single_app
fi

# Prints "ok", or "ok|{account-jid}" when the contact's row carries its account.
RESULT=$(osascript - "$JID" "$ACCOUNT" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set contactJID to item 1 of argv
    set acct to item 2 of argv
    set rowPrefix to "contact-row-" & contactJID
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "contacts" "Contacts window not found" "contactWin")
            -- A contact in several groups has a row in each, all with the same identifier. A longer JID can start with
            -- this one, so each identifier is checked whole.
            set rowIds to {}
            repeat with foundId in (my collectIdentifiers(contactWin, rowPrefix, 0, 30))
                set rowText to (contents of foundId) as text
                if acct is "" then
                    set rowMatches to (my isExactly(rowText, rowPrefix)) or (my startsExactly(rowText, rowPrefix & "|"))
                else
                    set rowMatches to my isExactly(rowText, rowPrefix & "|" & acct)
                end if
                if rowMatches and (my countOf(rowText, rowIds)) is 0 then set end of rowIds to rowText
            end repeat
            if (count of rowIds) is 0 then
                if acct is "" then return "ERROR: contact row not found for " & contactJID
                return "ERROR: contact row not found for " & contactJID & " on " & acct & " (--account applies only to a JID in the contacts of several accounts)"
            end if
            if (count of rowIds) > 1 then return "ERROR: " & contactJID & " is in the contacts of several accounts; pass --account ACCOUNT_JID"
            set targetId to item 1 of rowIds
            set targetRow to my findByAttr(contactWin, "AXIdentifier", targetId, 0, 30)
            if targetRow is missing value then return "ERROR: contact row not found for " & contactJID
            $(ducko_as_click_context_menu_item "Get Info" 'targetRow' 'contactWin' "Get Info menu item not found" continue direct)
            if my isExactly(targetId, rowPrefix) then return "ok"
            return "ok" & (my idSuffix(rowPrefix, targetId))
        end tell
    end tell
end run
APPLESCRIPT
)

if [[ "$RESULT" != ok && "$RESULT" != "ok|"* ]]; then
    echo "$RESULT" >&2
    exit 1
fi
# Left empty when the row names no account, so the window is then found by the JID alone.
WINDOW_ACCOUNT="$ACCOUNT"
if [[ -z "$WINDOW_ACCOUNT" ]]; then
    WINDOW_ACCOUNT="${RESULT#ok}"
    WINDOW_ACCOUNT="${WINDOW_ACCOUNT#|}"
fi

# The Name row shows the saved name on one line, and nothing for an empty one, which the app saves as no name.
EXPECTED_NAME=$(ducko_one_line "$NAME")

ACTION_RESULT=$(osascript - "$JID" "$WINDOW_ACCOUNT" "$ACTION" "$BUTTON_ID" "$NAME" "$GROUP" "$EXPECTED_NAME" << APPLESCRIPT
$(ducko_as_handlers)

-- The value of the text element textElem as text, "" when it has none, or missing value when there is no element or
-- its value cannot be read.
on textValueOf(textElem)
    if textElem is missing value then return missing value
    tell application "System Events"
        try
            set shownValue to value of textElem
        on error
            return missing value
        end try
    end tell
    if shownValue is missing value then return ""
    return shownValue as text
end textValueOf

-- The value of the text under infoWin whose identifier is textId, as textValueOf reads it.
on textValueById(infoWin, textId)
    return my textValueOf(my findByAttr(infoWin, "AXIdentifier", textId, 0, 30))
end textValueById

-- Whether the lines under the Status row (contact-info-status-lines, one text with a line each) hold a line that
-- starts with linePrefix, contains lineMiddle and ends with lineSuffix. A window without the lines holds none.
on showsStatusLine(infoWin, linePrefix, lineMiddle, lineSuffix)
    set statusLines to my textValueById(infoWin, "contact-info-status-lines")
    if statusLines is missing value then return false
    repeat with statusLine in (paragraphs of statusLines)
        set lineText to contents of statusLine
        considering case
            -- An empty part matches any line, since AppleScript finds no text starting with an empty one.
            if (linePrefix is "" or lineText starts with linePrefix) and lineText ends with lineSuffix and (lineMiddle is "" or lineText contains lineMiddle) then return true
        end considering
    end repeat
    return false
end showsStatusLine

-- The value of the read-only Name row (contact-info-name). An empty name may leave no text element at all, which
-- reads as "". A value that cannot be read is missing value, so it never passes for an empty name.
on nameRowValue(infoWin)
    set nameText to my findByAttr(infoWin, "AXIdentifier", "contact-info-name", 0, 30)
    if nameText is missing value then return ""
    return my textValueOf(nameText)
end nameRowValue

-- "" once the Status row of infoWin says the contact sees your status, else what the row reads instead.
on missingSharedStatus(infoWin)
    set statusLabel to my textValueById(infoWin, "contact-info-status")
    if statusLabel is missing value then return "the window shows no Status row"
    considering case
        if statusLabel is "Shared both ways" or (statusLabel starts with "Only " and statusLabel ends with " sees yours") then return ""
    end considering
    return "the Status row reads " & statusLabel
end missingSharedStatus

-- "" once infoWin shows the outcome of infoAction, pressed through buttonId, else what the window still lacks.
-- expectedGroup is the group picked for an edit, "None" for no group, or "" when the edit picked none.
on missingOutcome(infoWin, infoAction, buttonId, expectedName, expectedGroup)
    if infoAction is "block" then
        -- Once the server confirms, Block turns into Unblock and back.
        set wantedId to "contact-info-block"
        if buttonId is "contact-info-block" then set wantedId to "contact-info-unblock"
        if (my findByAttr(infoWin, "AXIdentifier", wantedId, 0, 30)) is missing value then return "the window does not offer " & wantedId
    else if infoAction is "remove" then
        -- A removed contact leaves the window without its In Your Contacts section and its Remove button.
        if (my findByAttr(infoWin, "AXIdentifier", "contact-info-remove", 0, 30)) is not missing value then return "the window still offers contact-info-remove"
        if (my findByAttr(infoWin, "AXIdentifier", "contact-info-status", 0, 30)) is not missing value then return "the window still shows the contact in your contacts"
    else if infoAction is "edit" then
        if (my findByAttr(infoWin, "AXIdentifier", "contact-info-name-field", 0, 30)) is not missing value then return "editing did not end"
        -- A contact removed meanwhile leaves no Name row either, which would read as no name.
        if (my findByAttr(infoWin, "AXIdentifier", "contact-info-status", 0, 30)) is missing value then return "the window no longer shows the contact in your contacts"
        set shownName to my nameRowValue(infoWin)
        if shownName is missing value then return "the Name row cannot be read"
        set namesDiffer to not (my isExactly(shownName, expectedName))
        if namesDiffer and expectedName is "" then return "the Name row shows " & shownName & " instead of no name"
        if namesDiffer then return "the Name row does not show " & expectedName
        if expectedGroup is not "" then
            -- The Group row shows the one group picked, or None for no group.
            set shownGroup to my textValueById(infoWin, "contact-info-group")
            if shownGroup is missing value then return "the window shows no Group row"
            if not (my isExactly(shownGroup, expectedGroup)) then return "the Group row shows " & shownGroup & " instead of " & expectedGroup
        end if
    else if infoAction is "share-status" then
        -- Approving their request lets them see your status. Sharing before they ask adds a line instead.
        set sharedMessage to my missingSharedStatus(infoWin)
        if sharedMessage is "" then return ""
        if my showsStatusLine(infoWin, "", " can see your status as soon as ", " asks.") then return ""
        return sharedMessage & " and no line under it says they can see your status"
    else if infoAction is "ask-to-see" then
        set statusLabel to my textValueById(infoWin, "contact-info-status")
        if statusLabel is missing value then return "the window shows no Status row"
        considering case
            -- An answer to asking lets you see their status. While the request waits, a line under the row says so.
            if statusLabel is "Shared both ways" or statusLabel is "Only you see theirs" then return ""
        end considering
        if my showsStatusLine(infoWin, "Waiting for ", "", " to answer.") then return ""
        return "the Status row reads " & statusLabel & " and no line under it says your request is waiting"
    end if
    return ""
end missingOutcome

on run argv
    set contactJID to item 1 of argv
    set acct to item 2 of argv
    set infoAction to item 3 of argv
    set buttonId to item 4 of argv
    set newName to item 5 of argv
    set groupName to item 6 of argv
    set expectedName to item 7 of argv
    -- The form of each Contact Info window carries contact-info-window-{jid}|{account-jid}.
    set infoPrefix to "contact-info-window-" & contactJID & "|"
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_await_content_window infoPrefix acct 10 "the Contact Info window did not open" 'Contact Info is open for " & contactJID & " on several accounts; pass --account ACCOUNT_JID' infoWin infoId)
            if infoAction is "__none__" then return "ok"
            $(ducko_as_require_front_window "infoWin" "the Contact Info window")
            -- A leftover confirmation would otherwise be the one this step confirms.
            if (count of sheets of infoWin) > 0 then return "ERROR: a dialog is already open in the Contact Info window"
            -- A leftover notice would otherwise read as the outcome of this step.
            if (my findByAttr(infoWin, "AXIdentifier", "contact-info-roster-notice", 0, 30)) is not missing value then return "ERROR: the Contact Info window already shows a notice; dismiss it with ducko-dismiss-roster-notice.sh info"
            -- The button of a blocked contact reads Unblock and carries its own identifier.
            if infoAction is "block" and (my findByAttr(infoWin, "AXIdentifier", "contact-info-unblock", 0, 30)) is not missing value then set buttonId to "contact-info-unblock"
            set actionButton to my findByAttr(infoWin, "AXIdentifier", buttonId, 0, 30)
            if actionButton is missing value then return "ERROR: the Contact Info window does not offer " & buttonId
            set outcomeShownBefore to false
            set approvesPendingRequest to false
            if infoAction is "block" or infoAction is "remove" then
                click actionButton
                -- Block and Remove ask first, and Unblock acts at once. The confirmation is pressed inside the dialog,
                -- so the step fails when no dialog appeared.
                if buttonId is "contact-info-block" then
$(ducko_as_confirm_in_dialog infoWin "Block" "block")
                else if buttonId is "contact-info-remove" then
$(ducko_as_confirm_in_dialog infoWin "Remove Contact" "remove")
                end if
            else if infoAction is "share-status" or infoAction is "ask-to-see" then
                -- An outcome the window shows already cannot tell that the press worked, so the press must then also
                -- take its button away.
                set outcomeShownBefore to ((my missingOutcome(infoWin, infoAction, buttonId, expectedName, groupName)) is "")
                -- Share My Status shows beside the pre-approval line only while the contact has also asked, and then it
                -- approves their request. The app drops the request, and with it the button, before the server
                -- confirms, so only the Status row tells that the approval went through.
                set approvesPendingRequest to (infoAction is "share-status" and outcomeShownBefore)
                click actionButton
            else if infoAction is "edit" then
                -- While editing, the Name field shows and the button reads Done.
                if (my findByAttr(infoWin, "AXIdentifier", "contact-info-name-field", 0, 30)) is missing value then click actionButton
                $(ducko_as_await_element '"contact-info-name-field"' infoWin window 5 'contact-info-name-field not found' nameField)
                if my isExactly(newName, expectedName) then
                    $(ducko_as_fill_element "nameField" "newName")
                else
                    -- A keystroke drops a line feed and types another line break as a letter, so paste a name whose
                    -- whitespace the app shows differently.
                    $(ducko_as_focus_element "nameField")
                    set the clipboard to newName
                    keystroke "a" using command down
                    keystroke "v" using command down
                end if
                $(ducko_as_await_field_value "nameField" "newName")
                if groupName is not "" then
$(ducko_as_pick_group '"contact-info-group-picker"' infoWin groupName '(my isExactly(groupName, "None"))')
                end if
                $(ducko_as_find_element_by_id 'buttonId' 'infoWin' 'Done button not found' 'doneButton')
                click doneButton
            end if
            -- The outcome is read from the window found again by its account on each pass, so a window that closed
            -- cannot pass for one where the pressed button went away.
            set infoAccount to my idSuffix(infoPrefix, infoId)
            set settleDeadline to (current date) + 10
            repeat
                delay 0.5
$(ducko_as_find_content_window infoPrefix infoAccount infoWin infoId)
                if infoWin is missing value then return "ERROR: the Contact Info window closed"
$(ducko_as_return_notice infoWin '"contact-info-roster-notice"' "the window shows a notice")
                set outcomeMessage to my missingOutcome(infoWin, infoAction, buttonId, expectedName, groupName)
                if outcomeMessage is "" and outcomeShownBefore and (my findByAttr(infoWin, "AXIdentifier", buttonId, 0, 30)) is not missing value then set outcomeMessage to "the window showed the outcome before the press and still offers " & buttonId
                if outcomeMessage is "" and approvesPendingRequest then set outcomeMessage to my missingSharedStatus(infoWin)
                if outcomeMessage is "" then return "ok"
                if (current date) > settleDeadline then return "ERROR: " & outcomeMessage
            end repeat
        end tell
    end tell
end run
APPLESCRIPT
)

if [[ "$ACTION" == "__none__" ]]; then
    ducko_check_result "$ACTION_RESULT" "Opened Contact Info for $JID"
else
    ducko_check_result "$ACTION_RESULT" "Contact Info action '$ACTION' for $JID succeeded"
fi
