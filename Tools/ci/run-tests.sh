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
first_half='BetterTileAppTests\.[A-R]'

names=()
pids=()
start() {
    local name="$1"
    shift
    Tools/test.sh "$logs/$name.log" --expected-runs 1 --skip-build --ignore-lock "$@" > "$logs/$name.out" 2>&1 &
    names+=("$name")
    pids+=("$!")
}
start Core --filter BetterTileCoreTests
start MacOS --filter BetterTileMacOSTests
start App-1 --filter "$first_half"
start App-2 --filter BetterTileAppTests --skip "$first_half"

failed=0
for index in "${!names[@]}"; do
    status=0
    wait "${pids[$index]}" || status=$?
    (( status == 0 )) || failed=1
    # GitHub folds each group. Other terminals print the markers as text.
    echo "::group::${names[$index]}: exit $status"
    cat "$logs/${names[$index]}.out"
    echo "::endgroup::"
    grep -h 'Test run with' "$logs/${names[$index]}.log" || true
    (( status == 0 )) || grep -hE '✘ Test ' "$logs/${names[$index]}.log" || true
done
exit "$failed"
