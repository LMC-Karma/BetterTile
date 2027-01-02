#!/bin/bash
# Exercise completion checks, per-product widths and runner exit propagation
# without launching AppKit.
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
tools="$script_dir/.."
work="$(mktemp -d)"
trap 'rm -r "$work"' EXIT
cat > "$work/complete" <<'LOG'
◇ Test run started.
✔ Test run with 10 tests in 1 suite passed after 0.100 seconds.
◇ Test run started.
━ Test run with 20 tests in 2 suites passed after 1.100 seconds with 1 known issue.
◇ Test run started.
✔ Test run with 30 tests in 3 suites passed after 2.100 seconds.
LOG
"$tools/check-test-log.sh" "$work/complete"
printf '%s\n' '◇ Test run started.' '✔ Test run with 1 test passed after 0.010 seconds.' > "$work/single"
"$tools/check-test-log.sh" "$work/single" 1
reject() {
    if "$tools/check-test-log.sh" "$1"; then
        echo "Accepted invalid log: $1" >&2
        exit 1
    fi
}
sed '$d' "$work/complete" > "$work/truncated"
reject "$work/truncated"
# The last product finishing cannot hide an earlier product exiting silently.
sed '2d' "$work/complete" > "$work/missing-middle"
reject "$work/missing-middle"
sed 's/20 tests/0 tests/' "$work/complete" > "$work/empty"
reject "$work/empty"
sed 's/passed after/failed after/' "$work/complete" > "$work/failed"
reject "$work/failed"
cat "$work/complete" "$work/complete" > "$work/duplicate"
reject "$work/duplicate"

# The stub records each call's width and arguments, one line per call, and
# prints the fixture for its --filter value when one exists.
mkdir "$work/bin" "$work/fixtures"
cat > "$work/bin/swift" <<'STUB'
#!/bin/bash
filter=""
previous=""
for argument in "$@"; do
    if [[ $previous == --filter ]]; then filter="$argument"; fi
    previous="$argument"
done
# One write for each call: the CI runner starts several calls at once.
call="${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH-unset}$(printf ' [%s]' "$@")"
printf '%s\n' "$call" >> "$TEST_COMPLETION_CALLS"
# The runner compiles the shader before the tests and names its folder.
printf '%s\n' "${BETTERTILE_TEST_SHADER_DIRECTORY:-}" > "$TEST_COMPLETION_SHADER"
[[ -f "$BETTERTILE_TEST_SHADER_DIRECTORY/BetterTile_BetterTileMacOS.bundle/Contents/Resources/default.metallib" ]] ||
    { echo 'No compiled shader before swift test.' >&2; exit 1; }
if [[ -n ${TEST_COMPLETION_STARTUP:-} ]]; then
    # Only one process can attach the build database. Keep the actual tests
    # running until all four parts have launched.
    mkdir "$TEST_COMPLETION_STARTUP" 2>/dev/null || { echo 'build.db: database is locked' >&2; exit 1; }
    sleep 0.2
    rmdir "$TEST_COMPLETION_STARTUP"
    cat "$TEST_COMPLETION_FIXTURE"
    for (( attempt = 0; attempt < 100; attempt++ )); do
        [[ $(wc -l < "$TEST_COMPLETION_CALLS") -eq 4 ]] && exit 0
        sleep 0.05
    done
    echo 'Test products did not overlap.' >&2
    exit 1
fi
if [[ -n $filter && -f "$TEST_COMPLETION_FIXTURES/$filter" ]]; then
    cat "$TEST_COMPLETION_FIXTURES/$filter"
else
    cat "$TEST_COMPLETION_FIXTURE"
fi
if [[ -z ${TEST_COMPLETION_FAILING:-} || $filter == "$TEST_COMPLETION_FAILING" ]]; then
    exit "${TEST_COMPLETION_EXIT:-0}"
fi
STUB
# Stands in for the Metal compiler: writes the file named after -o.
cat > "$work/bin/xcrun" <<'STUB'
#!/bin/bash
while [[ $# -gt 0 ]]; do
    if [[ $1 == -o ]]; then : > "$2"; fi
    shift
done
STUB
chmod +x "$work/bin/swift" "$work/bin/xcrun"
unset SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH TEST_COMPLETION_FAILING TEST_COMPLETION_EXIT
export PATH="$work/bin:$PATH" TEST_COMPLETION_FIXTURE="$work/single" TEST_COMPLETION_FIXTURES="$work/fixtures"
export TEST_COMPLETION_CALLS="$work/calls" TEST_COMPLETION_SHADER="$work/shader"
expect_calls() {
    printf '%s\n' "$@" > "$work/expected-calls"
    cmp "$work/expected-calls" "$work/calls" || { echo 'Unexpected swift test calls:' >&2; cat "$work/calls" >&2; exit 1; }
}
run() {
    : > "$work/calls"
    "$tools/test.sh" "$work/output" "$@" > /dev/null
}
fails() {
    : > "$work/calls"
    if "$tools/test.sh" "$work/output" "$@" > /dev/null 2>&1; then
        echo "Runner accepted: $*" >&2; exit 1
    else
        failure=$?
    fi
}
core_line="Tools/test.sh: BetterTileCoreTests runs with Swift Testing's default parallel width."
macos_line='Tools/test.sh: BetterTileMacOSTests runs with Swift Testing parallel width 8.'
app_line='Tools/test.sh: BetterTileAppTests runs with Swift Testing parallel width 32.'
default_line="Tools/test.sh: the filters name no single test product; Swift Testing's default parallel width applies."

# A full run tests each product in its own process with CI's width for it.
run
expect_calls 'unset [test] [--filter] [BetterTileCoreTests]' \
    '8 [test] [--filter] [BetterTileMacOSTests]' \
    '32 [test] [--filter] [BetterTileAppTests]'
{ echo "$core_line"; cat "$work/single"; echo "$macos_line"; cat "$work/single"; echo "$app_line"; cat "$work/single"; } \
    > "$work/expected-output"
cmp "$work/expected-output" "$work/output"
shader_dir="$(cat "$work/shader")"
[[ -n "$shader_dir" && ! -e "$shader_dir" ]] || { echo 'Runner left its shader folder behind.' >&2; exit 1; }
release_arguments='[test] [-c] [release] [-Xswiftc] [-enable-testing] [-Xswiftc] [-DBETTERTILE_TEST_HOOKS]'
run --release
expect_calls "unset $release_arguments [--filter] [BetterTileCoreTests]" \
    "8 $release_arguments [--filter] [BetterTileMacOSTests]" \
    "32 $release_arguments [--filter] [BetterTileAppTests]"

# CI tests one product per call and gets the same width from the runner.
run --expected-runs 1 --parallel --filter BetterTileCoreTests
expect_calls 'unset [test] [--parallel] [--filter] [BetterTileCoreTests]'
run --expected-runs 1 --parallel --filter BetterTileMacOSTests
expect_calls '8 [test] [--parallel] [--filter] [BetterTileMacOSTests]'
run --expected-runs 1 --parallel --filter BetterTileAppTests
expect_calls '32 [test] [--parallel] [--filter] [BetterTileAppTests]'
{ echo "$app_line"; cat "$work/single"; } > "$work/expected-output"
cmp "$work/expected-output" "$work/output"
# A filter that starts with a product name gets that product's width.
run --expected-runs 1 --filter 'BetterTileMacOSTests.*NativeFocus'
expect_calls '8 [test] [--filter] [BetterTileMacOSTests.*NativeFocus]'
run --expected-runs 1 --release --filter='^BetterTileAppTests\.LayoutWheelModelTests'
expect_calls "32 $release_arguments [--filter=^BetterTileAppTests\\.LayoutWheelModelTests]"
# Other filters keep Swift Testing's default width.
TEST_COMPLETION_FIXTURE="$work/complete" run --release --filter Example
expect_calls "unset $release_arguments [--filter] [Example]"
{ echo "$default_line"; cat "$work/complete"; } > "$work/expected-output"
cmp "$work/expected-output" "$work/output"
cat "$work/single" "$work/single" > "$work/double"
TEST_COMPLETION_FIXTURE="$work/double" run --expected-runs 2 --filter BetterTileAppTests.A --filter BetterTileMacOSTests.B
expect_calls 'unset [test] [--filter] [BetterTileAppTests.A] [--filter] [BetterTileMacOSTests.B]'

# An inherited width would apply to every product. Refuse it before testing.
SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 fails
[[ $failure == 2 && ! -s "$work/calls" ]] || { echo 'Runner accepted an inherited width.' >&2; exit 1; }
SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH= fails --expected-runs 1 --filter BetterTileAppTests
[[ $failure == 2 && ! -s "$work/calls" ]] || { echo 'Runner accepted an empty inherited width.' >&2; exit 1; }

# A product that exits 0 without its summary fails the full run.
sed '$d' "$work/single" > "$work/fixtures/BetterTileMacOSTests"
fails --release
[[ $(grep -c '' "$work/calls") == 3 ]] || { echo 'Runner stopped after an incomplete product.' >&2; exit 1; }
rm "$work/fixtures/BetterTileMacOSTests"
# A failing product keeps its exit status; later products still report.
export TEST_COMPLETION_EXIT=7 TEST_COMPLETION_FAILING=BetterTileMacOSTests
fails --release
[[ $failure == 7 ]] || { echo 'Runner changed the failing exit status.' >&2; exit 1; }
[[ $(grep -c '' "$work/calls") == 3 ]] || { echo 'Runner skipped products after a test failure.' >&2; exit 1; }
# A build failure would repeat for every product, so the run stops there.
printf '%s\n' 'error: compile failed' > "$work/fixtures/BetterTileCoreTests"
export TEST_COMPLETION_EXIT=1 TEST_COMPLETION_FAILING=BetterTileCoreTests
fails
[[ $failure == 1 ]] || { echo 'Runner changed the build failure status.' >&2; exit 1; }
expect_calls 'unset [test] [--filter] [BetterTileCoreTests]'
rm "$work/fixtures/BetterTileCoreTests"
export TEST_COMPLETION_EXIT=7 TEST_COMPLETION_FAILING=BetterTileAppTests
fails --expected-runs 1 --filter BetterTileAppTests
[[ $failure == 7 ]] || { echo 'Runner changed a filtered failing exit status.' >&2; exit 1; }

# The CI runner tests every product at once. The App halves select and skip the
# same pattern, so together they run each App test once.
unset TEST_COMPLETION_EXIT TEST_COMPLETION_FAILING
ci_run() { : > "$work/calls"; "$tools/ci/run-tests.sh" "$work/ci" > "$work/ci-output" 2>&1; }
half='BetterTileAppTests\.([A-R]|Settings|[a-z])'
ci_run
sort "$work/calls" > "$work/sorted-calls"
printf '%s\n' "unset [test] [--skip-build] [--ignore-lock] [--filter] [BetterTileCoreTests]" \
    "8 [test] [--skip-build] [--ignore-lock] [--filter] [BetterTileMacOSTests]" \
    "32 [test] [--skip-build] [--ignore-lock] [--filter] [$half]" \
    "32 [test] [--skip-build] [--ignore-lock] [--filter] [BetterTileAppTests] [--skip] [$half]" |
    sort > "$work/expected-calls"
cmp "$work/expected-calls" "$work/sorted-calls" || { echo 'Unexpected CI test calls:' >&2; cat "$work/calls" >&2; exit 1; }
[[ $(grep -c '^[A-Za-z0-9-]*: exit 0\. .*Test run with' "$work/ci-output") == 4 ]] || { echo 'CI runner lost a part.' >&2; exit 1; }
# Reuse the logs above. A stale start line must not admit another startup.
TEST_COMPLETION_STARTUP="$work/database" ci_run || { cat "$work/ci-output" >&2; exit 1; }
# Failure before the first test must not prevent the other parts from running.
: > "$work/fixtures/$half"
if ci_run; then echo 'CI runner accepted a missing start.' >&2; exit 1; fi
[[ $(grep -c '^[A-Za-z0-9-]*: exit 0\. ' "$work/ci-output") == 3 ]] || exit 1
rm "$work/fixtures/$half"
# Lines of a part that is still running reach the CI log at once.
printf '%s\n' '◇ Test run started.' 'watchdog: still running' > "$work/fixtures/BetterTileCoreTests"
cp "$work/bin/swift" "$work/swift-stub"
printf '\n[[ $filter != BetterTileCoreTests ]] || until [[ -e "$TEST_COMPLETION_HOLD" ]]; do sleep 0.05; done\n' >> "$work/bin/swift"
TEST_COMPLETION_HOLD="$work/hold" ci_run & held=$!
for (( attempt = 0; attempt < 200; attempt++ )); do
    grep -q '^\[Core\] watchdog: still running$' "$work/ci-output" 2>/dev/null && break
    sleep 0.05
done
grep -q '^\[Core\] watchdog: still running$' "$work/ci-output" || { echo 'CI runner hides a running part.' >&2; exit 1; }
: > "$work/hold"
if wait "$held"; then echo 'CI runner accepted an unfinished Core.' >&2; exit 1; fi
cp "$work/swift-stub" "$work/bin/swift"
rm "$work/fixtures/BetterTileCoreTests"
# One failing or unfinished part fails the run, and the others still report.
for part in BetterTileCoreTests BetterTileMacOSTests "$half" BetterTileAppTests; do
    if TEST_COMPLETION_EXIT=7 TEST_COMPLETION_FAILING="$part" ci_run; then
        echo "CI runner hid the failure of $part." >&2; exit 1
    fi
    [[ $(grep -c '^[A-Za-z0-9-]*: exit 0\. ' "$work/ci-output") == 3 ]] || { echo 'CI runner lost a passing part.' >&2; exit 1; }
    sed '$d' "$work/single" > "$work/fixtures/$part"
    if ci_run; then echo "CI runner accepted an unfinished $part." >&2; exit 1; fi
    rm "$work/fixtures/$part"
done
# If the test shell dies, awk can still exit successfully after printing its log.
mkdir -p "$work/terminated/Tools/ci"
cp "$tools/ci/run-tests.sh" "$work/terminated/Tools/ci/"
cat > "$work/terminated/Tools/test.sh" <<'STUB'
#!/bin/bash
cat "$TEST_COMPLETION_FIXTURE" | tee "$1"
if [[ $1 == */App-1.log ]]; then kill -TERM "$$"; fi
STUB
chmod +x "$work/terminated/Tools/test.sh"
if "$work/terminated/Tools/ci/run-tests.sh" "$work/ci" > "$work/ci-output" 2>&1; then
    echo 'CI runner lost the terminated test shell.' >&2
    exit 1
fi
grep -q '^App-1: exit 143\.' "$work/ci-output"
echo 'test completion checks passed'
