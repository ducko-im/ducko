#!/bin/zsh
set -euo pipefail

# Builds the tests once, then runs the unit tests in parallel processes. Each process runs its tests serially, as CI does.
# Usage:
#   ./Scripts/test_bundles.sh                                   # Every unit-test target
#   ./Scripts/test_bundles.sh DuckoUITests DuckoCLITests        # These targets
#   ./Scripts/test_bundles.sh 'DuckoUITests:EmojiPanel|Chat'    # The target's tests whose ID matches the regex
#
# Exits non-zero when the build or any test fails, or when a target or regex runs no test. Each bundle's full output
# stays in the log folder printed at the end.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

cd "${PROJECT_ROOT}"

LOGS="$(mktemp -d "${TMPDIR:-/tmp}/ducko-test-bundles.XXXXXX")"
MAX_JOBS=10 # More at once pushes timed tests past their limit.

specs=("$@")
if (( ${#specs} == 0 )); then
    specs=($(sed -n 's/.*testTarget(name: "\([A-Za-z]*\)".*/\1/p' Package.swift))
fi
if (( ${#specs} == 0 )); then
    echo "error: Package.swift names no test target."
    exit 1
fi

if ! timeout -s INT -k 30 1200 swift build --build-tests >"$LOGS/build.log" 2>&1; then
    grep -E 'error:|warning:' "$LOGS/build.log" | sort -u | head -40 || true
    echo "error: The build failed. Its output is in $LOGS/build.log"
    exit 1
fi

helper="$(dirname "$(xcrun --find swift)")/../libexec/swift/pm/swiftpm-testing-helper"
platform="$(xcrun --show-sdk-platform-path)"

# The slow targets are split by the first letters of the suite names, and one slow test gets a job of its own. A last
# job of each target takes what no pattern here matches.
typeset -A shards
shards=(
    DuckoXMPPTests '[A-I] [J-L] M[a-zA-T] M[U-Z] [N-O] [P-R] S [T-Xa-w]'
    DuckoCoreTests '[A-B] C [D-M] [N-R]'
    DuckoUITests '[A-B] C [D-M] [N-S]'
    DuckoScriptTests 'ScriptValidationTests/.?shared [A-RT-Z]'
)

# run_job <target> <job name> <helper arguments...>
run_job() {
    local target=$1 job=$2
    shift 2
    local log="$LOGS/$job.log" bundle code=0
    bundle=(.build/debug/*.xctest/Contents/MacOS/$target(N))
    if (( ${#bundle} == 0 )); then
        echo "FAILED $job: no built bundle for $target"
        touch "$LOGS/failed"
        return
    fi
    # A background job starts with SIGINT ignored, which would fail the CLI's test of its default handling. The system's
    # perl and timeout drop DYLD variables, so env sets them last.
    perl -e '$SIG{INT} = $SIG{QUIT} = "DEFAULT"; exec @ARGV' timeout -k 30 600 \
        env DYLD_FRAMEWORK_PATH="$platform/Developer/Library/Frameworks" DYLD_LIBRARY_PATH="$platform/Developer/usr/lib" \
        "$helper" --test-bundle-path "$bundle[1]" "$bundle[1]" --testing-library swift-testing --no-parallel "$@" \
        >"$log" 2>&1 || code=$?
    local summary="$(grep -a 'Test run with' "$log" | tail -1 || true)"
    # The helper exits 69 when no test matches, which is fine for the job that takes what is left.
    if [[ $code == 69 && "$job" == *-rest ]]; then
        echo "passed $job: no tests left"
    elif (( code == 0 )) && [[ "$summary" == *"Test run with "[1-9]* ]]; then
        echo "passed $job: ${summary##*Test run with }"
    else
        echo "FAILED $job (exit $code): ${summary##*Test run with }"
        grep -aE 'recorded an issue|" failed after [0-9]' "$log" | head -20 || true
        touch "$LOGS/failed"
    fi
}

# start_job <target> <job name> <helper arguments...>
start_job() {
    while (( ${#jobstates} >= MAX_JOBS )); do sleep 0.2; done
    run_job "$@" &
}

filtered=0
for spec in "${specs[@]}"; do
    target=${spec%%:*}
    if [[ $spec == *:* ]]; then
        filtered=$((filtered + 1))
        start_job "$target" "$target-filtered-$filtered" --filter "$target\\..*(${spec#*:})"
    elif [[ -n ${shards[$target]:-} ]]; then
        number=0
        named=()
        for range in ${=shards[$target]}; do
            number=$((number + 1))
            named+=("$target\\.$range")
            start_job "$target" "$target-$number" --filter "$target\\.$range"
        done
        start_job "$target" "$target-rest" --filter "$target" --skip "${(j:|:)named}"
    else
        start_job "$target" "$target" --filter "$target"
    fi
done
wait

echo "Logs: $LOGS"
[[ ! -e "$LOGS/failed" ]] || exit 1
