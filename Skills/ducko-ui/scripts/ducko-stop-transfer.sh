#!/bin/bash
# Press the stop button on a file transfer in the active chat window.
# Only an upload or a direct transfer still waiting, uploading, sending or receiving shows the button; History shows none.
# Usage: ducko-stop-transfer.sh [TEXT]
#   No args:   the bottom-most such transfer
#   TEXT:      the first transfer whose bubble shows TEXT (e.g. the file name)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

exec "$SCRIPT_DIR/ducko-transfer-button.sh" stop-direct-transfer-button "Stopped transfer" "$@"
