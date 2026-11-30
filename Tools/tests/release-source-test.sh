#!/bin/bash
# Exercise only commit capture and publication arguments with command stubs.
# Never execute the release entrypoint, build, sign, or publish an artifact.
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
release_script="$script_dir/../release-beta.sh"
validated_commit=1111111111111111111111111111111111111111
advanced_commit=2222222222222222222222222222222222222222
remote_main="$validated_commit"
git() {
    case "$*" in
        'rev-parse HEAD') printf '%s\n' "$validated_commit" ;;
        'rev-parse origin/main') printf '%s\n' "$remote_main" ;;
        *) echo "Unexpected git command in source capture" >&2; return 1 ;;
    esac
}
gh() {
    [[ "$1 $2" == 'release create' ]] || return 1
    # The Download links use releases/latest/download/BetterTile.dmg, so every
    # release must also publish the fixed-name copy and its checksum.
    local stable_assets=0
    for argument in "$@"; do
        [[ "$argument" == "$work_dir/$stable_dmg_name" || "$argument" == "$work_dir/$stable_checksum_name" ]] \
            && stable_assets=$((stable_assets + 1))
    done
    [[ "$stable_assets" == 2 ]] || {
        echo "Publication must upload BetterTile.dmg and BetterTile.dmg.sha256." >&2
        return 1
    }
    while [[ $# -gt 0 ]]; do
        if [[ "$1" == --target ]]; then
            [[ "${2:-}" == "$validated_commit" ]] || {
                echo "Publication must target the validated source commit, even after main advances." >&2
                return 1
            }
            return 0
        fi
        shift
    done
    echo "Publication did not supply a target." >&2
    return 1
}
# Execute the exact capture and final publication commands rather than a copy
# of their policy. Their surrounding packaging commands are never evaluated.
capture="$(sed -n '/^    release_commit=.*git rev-parse HEAD/p' "$release_script")"
[[ -n "$capture" ]] || { echo "Release source commit is not captured." >&2; exit 1; }
eval "$capture"
remote_main="$advanced_commit"
tag=v0.0.0-beta
work_dir=/unused
dmg_name=fixture.dmg
checksum_name=fixture.sha256
stable_dmg_name=BetterTile.dmg
stable_checksum_name=BetterTile.dmg.sha256
appcast_path=/unused/appcast.xml
repo=fixture/repository
version=0.0.0
notes_path=/unused/notes.md
publication="$(awk '/^gh release create / { found = 1 } found && count++ < 3 { print }' "$release_script")"
[[ "$publication" == *'--title '*'--notes-file '* ]] || {
    echo "The three-line publication command was not found." >&2
    exit 1
}
eval "$publication"
# The feed retention checks must run, in publication mode, before the release
# is created: a feed that dropped earlier items must never become public.
retains_line="$(grep -n '^    validate_appcast_retains_prior "\$published_appcast_path" "\$appcast_path" "\$project_build"$' "$release_script" | cut -d: -f1 | head -1)"
universal_line="$(grep -n '^    validate_appcast_keeps_universal "\$appcast_path" "\$last_universal_build"$' "$release_script" | cut -d: -f1 | head -1)"
grep -q '^if \[\[ "\$dry_run" == false && "\${BETTERTILE_FIRST_RELEASE:-}" != 1 \]\]; then$' "$release_script" || {
    echo "The appcast retention guard must run for every publication except a declared first release." >&2
    exit 1
}
grep -q 'BETTERTILE_FIRST_RELEASE is set, but build \$project_build follows published releases' "$release_script" || {
    echo "The first-release declaration must be refused after the first release." >&2
    exit 1
}
create_line="$(grep -n '^gh release create ' "$release_script" | cut -d: -f1 | head -1)"
[[ -n "$retains_line" && -n "$universal_line" && -n "$create_line" \
    && "$retains_line" -lt "$create_line" && "$universal_line" -lt "$create_line" ]] || {
    echo "The appcast retention checks must run before gh release create." >&2
    exit 1
}
# A failing retention check must stop the script, not only appear in order.
guard="$(sed -n '/^# The release replaces the public feed/,/^fi$/p' "$release_script")"
[[ "$guard" == *validate_appcast_retains_prior* && "$guard" == *validate_appcast_keeps_universal* ]] || {
    echo "The appcast retention guard block was not found." >&2
    exit 1
}
# Run the guard in its own bash process: errexit is ignored inside an `if`
# condition, so a subshell there could not show whether the guard stops.
for failing in retains universal pass; do
    output="$(GUARD="$guard" FAILING="$failing" bash -c '
        set -euo pipefail
        dry_run=false
        unset BETTERTILE_FIRST_RELEASE
        published_appcast_path=/unused appcast_path=/unused project_build=1 last_universal_build=15
        validate_appcast_retains_prior() { [[ "$FAILING" != retains ]]; }
        validate_appcast_keeps_universal() { [[ "$FAILING" != universal ]]; }
        eval "$GUARD"
        echo continued
    ' 2>/dev/null)" || true
    if [[ "$failing" == pass ]]; then
        [[ "$output" == continued ]] || { echo "The retention guard stopped a valid feed." >&2; exit 1; }
    else
        [[ "$output" != *continued* ]] || { echo "A failing $failing check did not stop the release." >&2; exit 1; }
    fi
done
# The Latest release is read by tag and rechecked before publication.
latest_check="$(grep -n 'The Latest release changed during validation' "$release_script" | cut -d: -f1 | head -1)"
[[ -n "$latest_check" && "$latest_check" -lt "$create_line" ]] \
    && grep -q 'input_feed_url="https://github.com/$repo/releases/download/$latest_tag/appcast.xml"' "$release_script" || {
    echo "The feed must be read from the Latest release by tag and rechecked before publication." >&2
    exit 1
}
# Execute the prior-feed source block and the publication recheck with a stub
# GitHub CLI, so their behaviour is tested, not only their presence.
source_block="$(sed -n '/^# >>> prior feed source$/,/^# <<< prior feed source$/p' "$release_script")"
recheck_block="$(sed -n '/^# >>> publication recheck$/,/^# <<< publication recheck$/p' "$release_script")"
[[ "$source_block" == *'gh api'* && "$recheck_block" == *'gh api'* ]] || {
    echo "The prior feed source or publication recheck block was not found." >&2
    exit 1
}
grep -q '^prepare_appcast_input "\$input_feed_url" ' "$release_script" || {
    echo "Publication must read the prior feed through input_feed_url." >&2
    exit 1
}
# The stub GitHub CLI reports the digest of these bytes, which the stub
# prepare_appcast_input writes as the downloaded feed.
feed_bytes='<rss>feed</rss>'
feed_digest="sha256:$(printf '%s' "$feed_bytes" | shasum -a 256 | cut -d' ' -f1)"
run_block() {
    BLOCK="$1" FEED_DIGEST="$feed_digest" FEED_BYTES="${FEED_BYTES-$feed_bytes}" bash -c '
        set -euo pipefail
        repo=fixture/repo
        feed_url=https://example.invalid/latest/appcast.xml
        last_universal_build=15
        gh() {
            case "$*" in
                # GH_FAIL makes one read print its normal value and then fail,
                # as a paginated read can after earlier pages.
                "api repos/fixture/repo/releases/latest --jq .tag_name")
                    echo "${GH_LATEST:-v0.7.1-beta}"; [[ "${GH_FAIL:-}" != latest ]] ;;
                "api repos/fixture/repo/releases/tags/"*)
                    echo "${GH_DIGEST-$FEED_DIGEST}"; [[ "${GH_FAIL:-}" != digest ]] ;;
                "api repos/fixture/repo/releases --paginate --jq .[].tag_name")
                    printf "%s\n" ${GH_RELEASES:-v0.7.1-beta v0.7.0-beta}; [[ "${GH_FAIL:-}" != list ]] ;;
                *) echo "unexpected gh $*" >&2; return 1 ;;
            esac
        }
        published_appcast_path="$(mktemp)"
        version=0.7.2
        archive_dir=/unused
        prepare_appcast_input() { [[ "$4" == true || -n "${BETTERTILE_FIRST_RELEASE:-}" ]] || printf "%s" "${FEED_BYTES:-}" > "$published_appcast_path"; }
        eval "${PRE:-}"
        eval "$BLOCK"
        echo "continued input=${input_feed_url:-}"
    ' 2>/dev/null || true
}
expect_block() { # description, expected substring or "stops", block, env assignments...
    local description="$1" expected="$2" block="$3" output
    shift 3
    output="$(env "$@" bash -c "$(declare -f run_block); feed_digest='$feed_digest'; feed_bytes='$feed_bytes'; run_block \"\$0\"" "$block")"
    if [[ "$expected" == stops ]]; then
        [[ "$output" != *continued* ]] || { echo "$description: expected the release to stop." >&2; exit 1; }
    else
        [[ "$output" == *"$expected"* ]] || { echo "$description: expected '$expected', got '$output'." >&2; exit 1; }
    fi
}
expect_block "publication reads the feed by tag" \
    "input=https://github.com/fixture/repo/releases/download/v0.7.1-beta/appcast.xml" \
    "$source_block" dry_run=false project_build=24
expect_block "first-release declaration after build 15" stops \
    "$source_block" dry_run=false project_build=24 BETTERTILE_FIRST_RELEASE=1
expect_block "dry run ignores the first-release declaration" \
    "input=https://example.invalid/latest/appcast.xml" \
    "$source_block" dry_run=true project_build=24 BETTERTILE_FIRST_RELEASE=1
expect_block "unreadable asset digest" stops \
    "$source_block" dry_run=false project_build=24 GH_DIGEST=none
expect_block "downloaded bytes differ from the asset digest" stops \
    "$source_block" dry_run=false project_build=24 FEED_BYTES='<rss>other</rss>'
expect_block "empty asset digest" stops \
    "$source_block" dry_run=false project_build=24 GH_DIGEST=
expect_block "release list read fails after printing" stops \
    "$source_block" dry_run=false project_build=24 GH_FAIL=list
expect_block "unexpected Latest tag format" stops \
    "$source_block" dry_run=false project_build=24 GH_LATEST=latest
expect_block "empty release list" stops \
    "$source_block" dry_run=false project_build=24 GH_RELEASES=" "
recheck_state="latest_tag=v0.7.1-beta prior_feed_digest=$feed_digest releases_at_start=\$'v0.7.0-beta\\nv0.7.1-beta'"
expect_block "unchanged state publishes" "continued" "$recheck_block" PRE="$recheck_state"
expect_block "another release became Latest" stops "$recheck_block" PRE="$recheck_state" GH_LATEST=v0.7.2-beta
expect_block "the prior appcast was replaced" stops "$recheck_block" PRE="$recheck_state" \
    GH_DIGEST="sha256:$(printf '%064d' 1)"
expect_block "another release appeared" stops "$recheck_block" PRE="$recheck_state" \
    GH_RELEASES="v0.7.1-beta v0.7.0-beta v0.7.3-beta"
for failing_read in latest digest list; do
    expect_block "recheck $failing_read read fails after printing" stops "$recheck_block" \
        PRE="$recheck_state" GH_FAIL="$failing_read"
done
grep -q '^last_universal_build=15$' "$release_script" || {
    echo "The last universal build must be pinned to 15." >&2
    exit 1
}
echo "release-source tests passed"
