#!/bin/bash
set -euo pipefail

# Ducko pre-commit check, run by the hook that install-hooks.sh installs.
# A commit that stages no lint input can't change lint's verdict, so it skips lint. Swift files under Skills/ are
# not linted. The C headers and module maps count because Periphery's build compiles the CLibxml2 and CDnssd shims.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

git diff --cached --name-only |
    grep -v '^Skills/' |
    grep -qE '\.swift$|\.(h|modulemap)$|(^|/)Package\.resolved$|\.swiftlint\.yml$|^\.swiftformat$|^Scripts/(lint|periphery)\.sh$' ||
    exit 0
exec "${SCRIPT_DIR}/lint.sh"
