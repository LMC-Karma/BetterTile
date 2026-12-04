#!/bin/bash
# Execute the release validation block with stubs. Never build, sign or publish.
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
tools="$(cd "$script_dir/.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/release-completion-test.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
[[ "$scratch" == "${TMPDIR:-/tmp}"/* ]] || {
    echo "Release completion fixtures must use TMPDIR (or /tmp when unset)." >&2
    exit 1
}
mkdir "$scratch/bin"
# Each swift test call prints one product's fixture and records its width.
cat > "$scratch/bin/swift" <<'STUB'
#!/bin/bash
if [[ "$1" == test ]]; then
    printf '%s %s\n' "${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH-unset}" "$*" >> "$RELEASE_TEST_CALLS"
    cat "$RELEASE_TEST_FIXTURE"
    exit "${RELEASE_TEST_EXIT:-0}"
fi
touch "$RELEASE_TEST_BUILT"
STUB
cat > "$scratch/bin/xcodebuild" <<'STUB'
#!/bin/bash
touch "$RELEASE_TEST_BUILT"
STUB
# The test runner precompiles Metal. Stub it here too, so this shell test
# exercises completion checks without requiring macOS or a real compiler.
cat > "$scratch/bin/xcrun" <<'STUB'
#!/bin/bash
while [[ $# -gt 0 ]]; do
    if [[ $1 == -o ]]; then : > "$2"; fi
    shift
done
STUB
chmod +x "$scratch/bin/swift" "$scratch/bin/xcodebuild" "$scratch/bin/xcrun"
export PATH="$scratch/bin:$PATH" RELEASE_TEST_BUILT="$scratch/built"
export RELEASE_TEST_FIXTURE="$scratch/fixture" RELEASE_TEST_CALLS="$scratch/calls"
unset SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH
# Select the actual entrypoint block so a raw swift test regression is caught.
validation="$(sed -n '/^echo "Running tests and builds\.\.\."$/,/^app_path=/p' "${RELEASE_COMPLETION_SCRIPT:-$tools/release-beta.sh}" | sed '$d')"
[[ -n "$validation" ]]
run_validation() {
    : > "$RELEASE_TEST_CALLS"
    script_dir="$tools" work_dir="$scratch" debug_derived_data="$scratch/debug" derived_data="$scratch/release" \
        bash -euo pipefail -c "$validation"
}
printf '%s\n' '◇ Test run started.' > "$RELEASE_TEST_FIXTURE"
if run_validation > "$scratch/truncated-output" 2>&1; then
    echo 'Release accepted an incomplete zero-exit test run.' >&2; exit 1
fi
[[ ! -e "$RELEASE_TEST_BUILT" ]] || { echo 'Release built after incomplete tests.' >&2; exit 1; }
printf '%s\n' '◇ Test run started.' '✔ Test run with 10 tests passed after 0.100 seconds.' > "$RELEASE_TEST_FIXTURE"
run_validation > "$scratch/complete-output" 2>&1
[[ -e "$RELEASE_TEST_BUILT" ]]
[[ -f "$scratch/tests.log" ]]
# Release tests each product in its own process with CI's width for it.
printf '%s\n' 'unset test --filter BetterTileCoreTests' '8 test --filter BetterTileMacOSTests' \
    '32 test --filter BetterTileAppTests' > "$scratch/expected-calls"
cmp "$scratch/expected-calls" "$RELEASE_TEST_CALLS"
grep -v '^Tools/test.sh: ' "$scratch/tests.log" > "$scratch/test-output"
cat "$RELEASE_TEST_FIXTURE" "$RELEASE_TEST_FIXTURE" "$RELEASE_TEST_FIXTURE" | cmp - "$scratch/test-output"
rm "$RELEASE_TEST_BUILT"
if RELEASE_TEST_EXIT=7 run_validation > "$scratch/failed-output" 2>&1; then
    echo 'Release accepted a failing test command.' >&2; exit 1
fi
[[ ! -e "$RELEASE_TEST_BUILT" ]]
if BT_SNAPSHOT_DIR="$scratch/snapshots" run_validation > "$scratch/snapshot-output" 2>&1; then
    echo 'Release accepted snapshot export during suite validation.' >&2; exit 1
fi
[[ ! -e "$RELEASE_TEST_BUILT" ]]
# An inherited width would replace CI's widths for every product.
if SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=64 run_validation > "$scratch/width-output" 2>&1; then
    echo 'Release accepted an inherited test width.' >&2; exit 1
fi
[[ ! -e "$RELEASE_TEST_BUILT" && ! -s "$RELEASE_TEST_CALLS" ]]
echo 'release test completion checks passed'
