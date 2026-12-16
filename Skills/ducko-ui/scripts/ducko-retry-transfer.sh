#!/bin/bash
# Press Retry on a failed file transfer in the active chat window.
# A failed upload and a failed direct send show it; History shows none.
# Usage: ducko-retry-transfer.sh [TEXT]
#   No args:   the bottom-most such transfer
#   TEXT:      the first transfer whose bubble shows TEXT (e.g. the file name)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

exec "$SCRIPT_DIR/ducko-transfer-button.sh" retry-transfer-button "Retried transfer" "$@"
