#!/bin/bash
# Right-click a message in the active chat window and select Reveal in Finder.
# Only messages with a file on this Mac offer the item: one received or sent directly, or one the user uploaded that is
# still there and, for a picture, unchanged. A link a contact sent does not.
# Usage: ducko-reveal.sh [TEXT]
#   No args:   reveals the last message's files
#   TEXT:      reveals the first message showing TEXT (e.g. the file name)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

exec "$SCRIPT_DIR/ducko-file-menu.sh" "Reveal in Finder" "Revealed in Finder" "$@"
