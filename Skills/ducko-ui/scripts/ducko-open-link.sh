#!/bin/bash
# Open an xmpp: link in the DuckoUITest copy as another app would, launching the copy when it isn't running.
# ducko-launch.sh builds the copy, so run that first. A plain `open LINK` would start the copy without a profile, on
# another store.
# Usage: ducko-open-link.sh [--restore-windows] LINK
#   --restore-windows: launch the copy with the windows macOS saved from its last run, which every other launch by a
#                      ducko-ui script ignores. Only while the copy isn't running
#   LINK: the xmpp: link, in single quotes, since the shell reads ; and ? itself
# A launch uses DUCKO_PROFILE, or the profile `uitest` without one, and waits for a window. A running copy keeps the
# profile it has. The script doesn't check what the link opened.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

RESTORES_WINDOWS=no
if [[ "${1:-}" == --restore-windows ]]; then
    RESTORES_WINDOWS=yes
    shift
fi
LINK="${1:-}"
if (( $# != 1 )) || [[ "$LINK" != [xX][mM][pP][pP]:* ]]; then
    echo "Usage: ducko-open-link.sh [--restore-windows] LINK" >&2
    exit 1
fi

COPY="$(ducko_copy_path)"
if [[ ! -d "$COPY" ]]; then
    echo "ERROR: no DuckoUITest copy at $COPY; build it with ducko-launch.sh first" >&2
    exit 1
fi
RUNNING=$(pgrep -x DuckoUITest || true)
if [[ -n "$RUNNING" && "$RESTORES_WINDOWS" == yes ]]; then
    echo "ERROR: --restore-windows needs a launch, but DuckoUITest is running; stop it with ducko-stop.sh first" >&2
    exit 1
fi

PROFILE="${DUCKO_PROFILE:-uitest}"
OPEN_ARGUMENTS=(-a "$COPY" --env "DUCKO_PROFILE=$PROFILE" "$LINK")
if [[ "$RESTORES_WINDOWS" == no ]]; then
    OPEN_ARGUMENTS+=(--args -ApplePersistenceIgnoreState YES)
fi
open "${OPEN_ARGUMENTS[@]}"

if [[ -n "$RUNNING" ]]; then
    echo "Link handed to the running DuckoUITest"
    exit 0
fi
DEADLINE=$((SECONDS + 15))
while ((SECONDS < DEADLINE)); do
    if "$SCRIPT_DIR/ducko-window-id.sh" >/dev/null 2>&1; then
        echo "DuckoUITest launched with the link under the profile $PROFILE"
        exit 0
    fi
    sleep 1
done
echo "ERROR: DuckoUITest showed no window within 15 seconds of the link" >&2
exit 1
