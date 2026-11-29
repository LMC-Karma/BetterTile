#!/bin/bash
# Exercise only the release tool's app version reader against fixture build
# settings. Never execute the release entrypoint, build, sign, or publish.
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
release_script="$script_dir/../release-beta.sh"
reader="$(awk '/^app_build_setting\(\) \{$/ { found = 1 } found { print } found && /^\}$/ { exit }' "$release_script")"
[[ "$reader" == *'and target BetterTile:'* ]] || {
    echo "The app version reader was not found." >&2
    exit 1
}
eval "$reader"

failures=0
# expect DESCRIPTION KEY EXPECTED
expect() {
    local actual
    actual="$(app_build_setting "$2")"
    if [[ "$actual" == "$3" ]]; then
        echo "ok: $1"
    else
        echo "not ok: $1 (got '$actual', expected '$3')" >&2
        failures=$((failures + 1))
    fi
}

# The Dock tile plug-in's block comes first and carries other values.
build_settings='Build settings for action build and target BetterTileDockTile:
    CURRENT_PROJECT_VERSION = 99
    MARKETING_VERSION = 9.9.9

Build settings for action build and target BetterTile:
    CURRENT_PROJECT_VERSION = 20
    MARKETING_VERSION = 0.7.0
    MARKETING_VERSION_SUFFIX = ignored

Build settings for action build and target BetterTileLater:
    MARKETING_VERSION = 8.8.8'
expect "reads the app's marketing version, not another target's" MARKETING_VERSION 0.7.0
expect "reads the app's build, not another target's" CURRENT_PROJECT_VERSION 20

build_settings='Build settings for action build and target BetterTileDockTile:
    MARKETING_VERSION = 9.9.9'
expect "reads nothing when the app target is missing" MARKETING_VERSION ""

if [[ "$failures" -eq 0 ]]; then
    echo "release version tests passed"
else
    echo "release version tests failed: $failures" >&2
    exit 1
fi
