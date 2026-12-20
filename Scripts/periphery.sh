#!/bin/bash
set -euo pipefail

# Ducko unused-code scan (read-only, exits non-zero on findings)
# Usage:
#   ./Scripts/periphery.sh   # Build with tests, then scan the index store

# Apple's git wrapper pre-sets SDKROOT (and friends) to the Command Line Tools SDK for every child process,
# hooks included. That SDK lacks the Swift macro plugins, so the build below fails with "plugin for module
# 'SwiftUIMacros' not found". Unset them so swift uses the Xcode SDK that xcode-select names.
unset SDKROOT CPATH LIBRARY_PATH MANPATH

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

cd "${PROJECT_ROOT}"

check_tool() {
    if ! command -v "$1" &> /dev/null; then
        echo "error: $1 not found. Install via: brew install $2"
        exit 1
    fi
}
check_tool periphery periphery-pro/tap/periphery-cli

# Periphery's own build looks for the index store where the native build system writes it, but Swift's default
# build system writes it under `.build/out`. Build first, then point Periphery at the store `swift build` produced.
swift build --build-tests
BIN_PATH="$(swift build --show-bin-path)"
INDEX_STORE="${BIN_PATH%/Products/*}"

# The sibling IntegrationTests package consumes DuckoCore, DuckoData and DuckoXMPP as library products. Periphery
# scans only the root package, so without --retain-public it would flag their externally used public symbols.
periphery scan --quiet --strict --retain-public --index-store-path "$INDEX_STORE"
