#!/bin/bash
# Right-click a message in the active chat window and select Save to Downloads.
# Only messages with a file shared as a link offer the item. The user's own upload offers it only once its file is gone or,
# for a picture, was changed. The save runs after the menu closes: a failure shows in the send error over the composer.
# Usage: ducko-save-to-downloads.sh [TEXT]
#   No args:   saves the last message's files
#   TEXT:      saves the first message showing TEXT (e.g. the file name)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

exec "$SCRIPT_DIR/ducko-file-menu.sh" "Save to Downloads" "Chose Save to Downloads" "$@"
