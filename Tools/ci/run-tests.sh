#!/bin/bash
# Run the built test products at the same time, each in its own process.
# Separate processes also keep AppKit rendering tests from delaying app-model
# tasks. The App tests need the main thread, so they run in two halves. The
# second half skips exactly what the first half selects: no test is left out.
# Tools/test.sh sets each product's parallel width, the same one that a release
# run uses.
set -uo pipefail
if [[ $# -ne 1 ]]; then
    echo "Usage: $0 LOG_DIRECTORY (build first with swift build --build-tests)" >&2
    exit 2
fi
cd "$(dirname "$0")/../.."
logs="$1"
mkdir -p "$logs"
# Include Settings suites and file-level tests that start with a lowercase
# letter here. This balances rendering and model work across both processes.
first_half='BetterTileAppTests\.([A-R]|Settings|[a-z])'

names=()
pids=()
start() {
    local name="$1" log="$logs/$1.log" pid
    shift
    : > "$log" || exit 1
    # Wait on a shell that runs the pipeline in the foreground. On macOS Bash
    # 3.2, waiting on awk alone can hide a signal that killed the test shell.
    (
        Tools/test.sh "$log" --expected-runs 1 --skip-build --ignore-lock "$@" 2>&1 |
            awk -v name="$name" '{ print "[" name "] " $0; fflush() }'
    ) &
    pid=$!
    names+=("$name")
    pids+=("$pid")
    # Even --skip-build can open SwiftPM's build.db. Let one process finish
    # startup before the next enters it. Collect every exit status below.
    while kill -0 "$pid" 2>/dev/null && ! grep -q 'Test run started\.' "$log"; do
        sleep 0.05
    done
}
# Start the longest parts first so their tests overlap the remaining starts.
start App-1 --filter "$first_half"
start App-2 --filter BetterTileAppTests --skip "$first_half"
start MacOS --filter BetterTileMacOSTests
start Core --filter BetterTileCoreTests

failed=0
statuses=()
for pid in "${pids[@]}"; do
    status=0
    wait "$pid" || status=$?
    statuses+=("$status")
    (( status == 0 )) || failed=1
done
echo
for index in "${!names[@]}"; do
    log="$logs/${names[$index]}.log"
    echo "${names[$index]}: exit ${statuses[$index]}. $(grep -h 'Test run with' "$log" || true)"
    (( statuses[index] == 0 )) || grep -hE '✘ Test ' "$log" || true
done
exit "$failed"
