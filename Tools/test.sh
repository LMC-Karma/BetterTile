#!/bin/bash
# Save the full output and reject successful exits from unfinished test products.
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
if [[ $# -lt 1 ]]; then
    echo "Usage: $0 LOG [--expected-runs N] [--release] [swift test arguments...]" >&2
    exit 2
fi
# Exporting every UI snapshot blocks the main actor long enough to invalidate
# timing tests. Capture separately with a filter selecting snapshot suites only.
if [[ ${BT_SNAPSHOT_DIR+x} ]]; then
    echo "Snapshot export is separate from suite validation. Unset BT_SNAPSHOT_DIR and retry; use swift test --filter '<SnapshotTests suite>' for captures." >&2
    exit 2
fi
# One inherited width would apply to every product and could put a release run
# on a width that CI does not use. product_width below is the only definition.
if [[ ${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH+x} ]]; then
    echo "Tools/test.sh sets the Swift Testing parallel width of each test product. Unset SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH and retry; to try another width, run swift test directly and check its log with Tools/check-test-log.sh." >&2
    exit 2
fi
log="$1"
shift
expected=3
if [[ ${1:-} == --expected-runs ]]; then
    expected="${2:-}"
    [[ "$expected" =~ ^[1-9][0-9]*$ ]] || { echo "Expected a positive run count." >&2; exit 2; }
    shift 2
fi
# Testability and hooks belong to this lane only. Keep Release product behaviour.
if [[ ${1:-} == --release ]]; then
    shift
    set -- -c release -Xswiftc -enable-testing -Xswiftc -DBETTERTILE_TEST_HOOKS "$@"
fi

# The Swift Testing parallel width of each test product. CI, release and local
# runs all take it from here. An empty width keeps Swift Testing's default.
# Without a cap, about 1,500 App tests run at once. One main-queue turn can
# then take more than 20 s, and tests with a one-minute time limit fail.
products="BetterTileCoreTests BetterTileMacOSTests BetterTileAppTests"
product_width() {
    case "$1" in
        BetterTileCoreTests) echo "" ;;
        # Bound native fixture contention while keeping rendering work parallel.
        BetterTileMacOSTests) echo 8 ;;
        # Bound window-fixture polling so event tasks can register their waits.
        # A wider cap preserves throughput while settings UI leases serialize snapshots.
        BetterTileAppTests) echo 32 ;;
    esac
}
# Print the product that a --filter value names, such as BetterTileAppTests
# or 'BetterTileMacOSTests.*NativeFocus'. Print nothing for any other filter.
filter_product() {
    local value="${1#^}" product
    for product in $products; do
        case "$value" in
            "$product" | "$product."* | "$product\\"*) echo "$product"; return ;;
        esac
    done
}
describe_width() {
    if [[ -n $2 ]]; then
        echo "Tools/test.sh: $1 runs with Swift Testing parallel width $2."
    else
        echo "Tools/test.sh: $1 runs with Swift Testing's default parallel width."
    fi
}
run_swift_test() {
    local width="$1"
    shift
    if [[ -n $width ]]; then
        SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="$width" swift test "$@"
    else
        swift test "$@"
    fi
}

# A filtered run uses the width of the product that all its filters name.
filters=0
named=""
mixed=0
filter_value_next=0
for argument in "$@"; do
    if (( filter_value_next )); then
        filter_value_next=0
        value="$argument"
    elif [[ $argument == --filter ]]; then
        filter_value_next=1
        continue
    elif [[ $argument == --filter=* ]]; then
        value="${argument#--filter=}"
    else
        continue
    fi
    filters=$((filters + 1))
    product="$(filter_product "$value")"
    if [[ -z $product || ( -n $named && $named != "$product" ) ]]; then
        mixed=1
    fi
    named="$product"
done

# Swift 6.3's default native build system skips LayoutWheelLiquid.metal. Compile
# it here for the Layout Wheel liquid tests; Swift Build (the Swift 6.4 default)
# also embeds its own copy in each test bundle.
shader_dir="$(mktemp -d)"
trap 'rm -r "$shader_dir"' EXIT
"$script_dir/build-test-shader.sh" "$shader_dir"
export BETTERTILE_TEST_SHADER_DIRECTORY="$shader_dir"

# Keep pipefail: a helper failure, build failure, or tee failure must fail this command.
if (( filters )); then
    if (( mixed )); then
        width=""
        echo "Tools/test.sh: the filters name no single test product; Swift Testing's default parallel width applies." | tee "$log"
    else
        width="$(product_width "$named")"
        describe_width "$named" "$width" | tee "$log"
    fi
    run_swift_test "$width" "$@" 2>&1 | tee -a "$log"
else
    # A full run calls swift test once for each product, with its width, as CI does.
    : > "$log"
    status=0
    for product in $products; do
        width="$(product_width "$product")"
        describe_width "$product" "$width" | tee -a "$log"
        starts="$(grep -c 'Test run started\.' "$log" || true)"
        if run_swift_test "$width" "$@" --filter "$product" 2>&1 | tee -a "$log"; then
            continue
        else
            product_status=$?
        fi
        (( status )) || status=$product_status
        # A build or launch failure would repeat for every later product.
        [[ "$(grep -c 'Test run started\.' "$log" || true)" != "$starts" ]] || break
    done
    (( status == 0 )) || exit "$status"
fi
"$script_dir/check-test-log.sh" "$log" "$expected"
