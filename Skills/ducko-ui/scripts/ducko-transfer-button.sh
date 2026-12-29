#!/bin/bash
# Press one of a file transfer's buttons in the active chat window, Stop, Retry, or Remove, or a picture. The wrappers
# ducko-stop-transfer.sh, ducko-retry-transfer.sh, ducko-remove-transfer.sh, and ducko-open-picture.sh name the button.
# Usage: ducko-transfer-button.sh <identifier> <done-label> [TEXT]
#   No TEXT:   presses the bottom-most such button
#   TEXT:      presses the button of the first bubble that shows TEXT (e.g. the file name)
#
# Every such button carries the same identifier, so Peekaboo picks the button by its position: the bottom-most one, or
# the one inside the smallest bubble, uploading row or receiving row enclosing TEXT. Its rank among all such buttons,
# from the top and then from the left on one line, is then pressed through System Events, which orders the buttons the
# same way by their own positions.
# A button in a row scrolled far out of view has no size, so Peekaboo and System Events both leave it out of their count.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

if [[ $# -lt 2 ]]; then
    echo "Usage: ducko-transfer-button.sh <identifier> <done-label> [TEXT]" >&2
    exit 1
fi
IDENTIFIER="$1"
DONE_LABEL="$2"
shift 2

TEXT="${1:-}"

# Prints "<rank> <count>": the chosen button's 1-based rank from the top, then from the left, and how many such buttons the window shows.
BUTTON_PICKER='
import json, sys
text = sys.argv[1]
identifier = sys.argv[2]
buttons = []
rows = []
hits = []
def walk(node):
    if isinstance(node, dict):
        ident = str(node.get("identifier") or "")
        label = str(node.get("description") or node.get("label") or "")
        bounds = node.get("bounds")
        if isinstance(bounds, dict):
            x, y = bounds.get("x", 0), bounds.get("y", 0)
            width, height = bounds.get("width", 0), bounds.get("height", 0)
            if ident == identifier:
                if width > 0 and height > 0:
                    buttons.append((y + height / 2, x + width / 2))
            elif ident.startswith("message-bubble") or ident in ("sending-file-row", "receiving-file-row"):
                rows.append((y, height, x, width))
            if text and text in label:
                hits.append((x + width / 2, y + height / 2))
        for value in node.values():
            walk(value)
    elif isinstance(node, list):
        for value in node:
            walk(value)
walk(json.load(sys.stdin))
buttons.sort()
if not buttons:
    sys.exit()
if not text:
    print(len(buttons), len(buttons))
    sys.exit()
def inside(point_x, point_y, row):
    return row[0] <= point_y <= row[0] + row[1] and row[2] <= point_x <= row[2] + row[3]
matches = []
for center_x, center_y in hits:
    enclosing = [row for row in rows if inside(center_x, center_y, row)]
    if not enclosing:
        continue
    smallest = min(enclosing, key=lambda row: row[1])
    for rank, (button_y, button_x) in enumerate(buttons, start=1):
        if inside(button_x, button_y, smallest):
            matches.append(rank)
if matches:
    print(min(matches), len(buttons))
'

WID=$("$SCRIPT_DIR/ducko-window-id.sh")
SHOT_DIR="$(mktemp -d)"
if ! ELEMENTS=$(peekaboo see --window-id "$WID" --capture-engine classic --path "$SHOT_DIR/ducko-transfer-button.png" --json 2>/dev/null); then
    rm -rf "$SHOT_DIR"
    echo "ERROR: Peekaboo could not read the chat window" >&2
    exit 1
fi
rm -rf "$SHOT_DIR"
PICK=$(printf '%s' "$ELEMENTS" | python3 -c "$BUTTON_PICKER" "$TEXT" "$IDENTIFIER" 2>/dev/null || true)

if [[ -z "$PICK" ]]; then
    echo "ERROR: no matching message or transfer shows that button" >&2
    exit 1
fi
read -r RANK COUNT <<< "$PICK"

RESULT=$(osascript - "$RANK" "$COUNT" "$IDENTIFIER" << APPLESCRIPT
$(ducko_as_handlers)
on collectByAttr(el, attrName, attrValue, depth, maxDepth)
    set acc to {}
    tell application "System Events"
        if depth > maxDepth then return acc
        try
            repeat with c in (UI elements of el)
                try
                    if (value of attribute attrName of c) is attrValue and (size of c as list) is not {0, 0} then set end of acc to contents of c
                end try
                set acc to acc & (my collectByAttr(c, attrName, attrValue, depth + 1, maxDepth))
            end repeat
        end try
    end tell
    return acc
end collectByAttr

on run argv
    set rankWanted to (item 1 of argv) as integer
    set countSeen to (item 2 of argv) as integer
    set buttonIdentifier to item 3 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.5
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "chat" "no chat window found" "chatWin")

            set stopButtons to my collectByAttr(chatWin, "AXIdentifier", buttonIdentifier, 0, 30)
            if (count of stopButtons) is not countSeen then return "ERROR: the messages changed while the window was read"

            repeat with candidate in stopButtons
                set candidatePosition to position of candidate as list
                set candidateX to item 1 of candidatePosition
                set candidateY to item 2 of candidatePosition
                set rankFound to 1
                repeat with other in stopButtons
                    set otherPosition to position of other as list
                    set otherX to item 1 of otherPosition
                    set otherY to item 2 of otherPosition
                    if otherY < candidateY or (otherY = candidateY and otherX < candidateX) then set rankFound to rankFound + 1
                end repeat
                if rankFound is rankWanted then
                    click candidate
                    return "ok"
                end if
            end repeat
            return "ERROR: no matching message or transfer shows that button"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "$DONE_LABEL"
