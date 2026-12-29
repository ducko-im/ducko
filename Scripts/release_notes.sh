#!/usr/bin/env bash
# Print a version's section of CHANGELOG.md without its heading, and fail when it is missing or empty.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VERSION=${1:?usage: release_notes.sh <version>}

# Match the version's section heading, whether bare (## 0.1.0 ...) or the bracketed
# Keep a Changelog form (## [0.1.0] ...). Stop at the next ## heading or at the trailing
# link-reference block ([0.1.0]: ...) so neither leaks in.
NOTES=$(awk -v ver="$VERSION" '
  /^## / { if (found) exit; if ($2 == ver || $2 == "[" ver "]") found=1; next }
  found && /^\[[^]]+\]:/ { exit }
  found { print }
' "$ROOT/CHANGELOG.md")

if [[ ! "$NOTES" =~ [^[:space:]] ]]; then
  echo "ERROR: CHANGELOG.md has no notes for ${VERSION}." >&2
  exit 1
fi

printf '%s\n' "$NOTES"
