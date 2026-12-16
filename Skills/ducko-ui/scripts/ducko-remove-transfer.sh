#!/bin/bash
# Press Remove on a failed upload in the active chat window.
# Only a failed upload shows it; History shows none.
# Usage: ducko-remove-transfer.sh [TEXT]
#   No args:   the bottom-most such transfer
#   TEXT:      the first transfer whose bubble shows TEXT (e.g. the file name)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

exec "$SCRIPT_DIR/ducko-transfer-button.sh" remove-transfer-button "Removed transfer" "$@"
