#!/bin/bash
# Exercise only the release tool's Dock tile plug-in binary check against small
# fixture bundles. Never execute the release entrypoint, build the app, sign,
# or publish. Needs macOS with the Xcode command-line tools (clang, nm, otool).
# Usage: release-dock-tile-test.sh [BUILT_PLUGIN_EXECUTABLE]
# With an argument, also check a plug-in binary that a Release build produced.
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
release_script="$script_dir/../release-beta.sh"
check="$(awk '/^check_dock_tile_plugin_binary\(\) \{$/ { found = 1 } found { print } found && /^\}$/ { exit }' "$release_script")"
[[ "$check" == *'nm -u'* ]] || {
    echo "The Dock tile plug-in check was not found." >&2
    exit 1
}
eval "$check"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# build NAME CLASS [UNDEFINED_SYMBOL]: an arm64 Mach-O bundle that defines an
# Objective-C class and, optionally, calls one undefined function. FIXTURE_ARCHS
# (default arm64) and FIXTURE_CODE (extra C code) change the fixture.
build() {
    local name="$1" class="$2" symbol="${3:-}" call="" architecture
    local -a architectures=()
    if [[ -n "$symbol" ]]; then
        # An assembler name avoids a clash with the SDK's own declaration.
        call="extern void bettertile_fixture_symbol(void) __asm__(\"_$symbol\");
void bettertile_fixture_call(void) { bettertile_fixture_symbol(); }"
    fi
    for architecture in ${FIXTURE_ARCHS:-arm64}; do
        architectures+=(-arch "$architecture")
    done
    cat > "$work/$name.m" <<EOF
#import <Foundation/Foundation.h>
@interface $class : NSObject
@end
@implementation $class
@end
$call
${FIXTURE_CODE:-}
EOF
    xcrun clang "${architectures[@]}" -bundle -fobjc-arc -framework Foundation \
        -Wl,-undefined,dynamic_lookup -o "$work/$name" "$work/$name.m"
}

build clean BetterTileDockTilePlugIn
build executor-check BetterTileDockTilePlugIn swift_task_isCurrentExecutor
build unexpected-executor BetterTileDockTilePlugIn swift_task_reportUnexpectedExecutor
build queue-assert BetterTileDockTilePlugIn dispatch_assert_queue
build check-isolated BetterTileDockTilePlugIn swift_task_checkIsolated
# Swift's assertion, fatal-error and try! entry points as Swift 6 names them.
build assertion BetterTileDockTilePlugIn '$ss17_assertionFailure__4file4line5flagss5NeverOs12StaticStringV_SSAHSus6UInt32VtF'
build fatal-error BetterTileDockTilePlugIn '$ss18_fatalErrorMessage__4file4line5flagss5NeverOs12StaticStringV_A2HSus6UInt32VtF'
build unexpected-error BetterTileDockTilePlugIn swift_unexpectedError
build debug-class BetterTileDebugDockTilePlugIn
# A force unwrap, array index or overflow compiles to a trap instruction with no
# symbol: brk on arm64, ud2 on x86_64.
trap_code='void bettertile_fixture_trap(void) { __builtin_trap(); }'
FIXTURE_CODE="$trap_code" build trap-arm64 BetterTileDockTilePlugIn
FIXTURE_ARCHS='arm64 x86_64' build universal BetterTileDockTilePlugIn
FIXTURE_ARCHS=x86_64 FIXTURE_CODE="$trap_code" build trap-x86_64 BetterTileDockTilePlugIn
FIXTURE_ARCHS='arm64 x86_64' FIXTURE_CODE="$trap_code" build trap-universal BetterTileDockTilePlugIn

failures=0
# expect DESCRIPTION pass|fail FIXTURE [CLASS]
expect() {
    local description="$1" outcome="$2" fixture="$3" output status=0
    shift 3
    output="$(check_dock_tile_plugin_binary "$work/$fixture" "$@" 2>&1)" || status=$?
    if [[ "$outcome" == pass && "$status" -eq 0 ]] || [[ "$outcome" == fail && "$status" -ne 0 ]]; then
        echo "ok: $description"
    else
        echo "not ok: $description (status $status: $output)" >&2
        failures=$((failures + 1))
    fi
}

expect "accepts a plug-in without isolation checks or traps" pass clean
expect "rejects an executor isolation check" fail executor-check
expect "rejects an unexpected-executor report" fail unexpected-executor
expect "rejects a dispatch queue assertion" fail queue-assert
expect "rejects a checked isolation call" fail check-isolated
expect "rejects an assertion or precondition" fail assertion
expect "rejects a fatal error" fail fatal-error
expect "rejects a try! failure" fail unexpected-error
expect "rejects a Release plug-in with the Debug class name" fail debug-class
expect "accepts the Debug class when asked for it" pass debug-class BetterTileDebugDockTilePlugIn
expect "rejects an arm64 trap instruction" fail trap-arm64
expect "accepts a universal plug-in without trap instructions" pass universal
expect "rejects an x86_64 trap instruction" fail trap-x86_64
expect "rejects a trap instruction in a universal plug-in" fail trap-universal
expect "rejects a missing binary" fail missing

if [[ $# -gt 0 ]]; then
    if output="$(check_dock_tile_plugin_binary "$1" 2>&1)"; then
        echo "ok: accepts the built plug-in $1"
    else
        echo "not ok: the built plug-in $1 ($output)" >&2
        failures=$((failures + 1))
    fi
fi

if [[ "$failures" -eq 0 ]]; then
    echo "release Dock tile plug-in tests passed"
else
    echo "release Dock tile plug-in tests failed: $failures" >&2
    exit 1
fi
