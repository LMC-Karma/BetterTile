#!/bin/bash

set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/release-appcast.sh
source "$script_dir/../lib/release-appcast.sh"

# The first-release opt-in must come from each test, never from the caller.
unset BETTERTILE_FIRST_RELEASE

scratch="$(mktemp -d "${TMPDIR:-/tmp}/release-appcast-test.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT

failures=0
pass() { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1" >&2; failures=$((failures + 1)); }

curl_status=200
curl_exit=0
curl_body='<rss>existing appcast</rss>'
curl_output="$scratch/appcast.xml"
curl() {
    printf '%s\n' "$curl_body" > "$curl_output"
    printf '%s' "$curl_status"
    return "$curl_exit"
}

echo "fetch_existing_appcast preserves a successful feed"
if fetch_existing_appcast "https://example.invalid/appcast.xml" "$curl_output" \
    && grep -q 'existing appcast' "$curl_output"; then
    pass "keeps the downloaded appcast after HTTP 200"
else
    fail "keeps the downloaded appcast after HTTP 200"
fi

echo "fetch_existing_appcast accepts a missing first-release feed"
curl_status=404
curl_body='not found'
if fetch_existing_appcast "https://example.invalid/appcast.xml" "$curl_output" \
    && [[ ! -e "$curl_output" ]]; then
    pass "removes the HTTP 404 response body"
else
    fail "removes the HTTP 404 response body"
fi

echo "fetch_existing_appcast rejects transport failures"
curl_status=000
curl_exit=7
curl_body='partial response'
if fetch_existing_appcast "https://example.invalid/appcast.xml" "$curl_output"; then
    fail "returns failure when curl cannot complete"
else
    pass "returns failure when curl cannot complete"
fi

echo "fetch_existing_appcast rejects unexpected HTTP statuses"
curl_status=500
curl_exit=0
curl_body='server error'
if error="$(fetch_existing_appcast "https://example.invalid/appcast.xml" "$curl_output" 2>&1)"; then
    fail "reports and rejects HTTP 500"
elif [[ "$error" == *"Unexpected HTTP 500"* ]]; then
    pass "reports and rejects HTTP 500"
else
    fail "reports and rejects HTTP 500"
fi

current_format="$scratch/current-format.xml"
printf '%s\n' '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item><sparkle:version>6</sparkle:version><sparkle:shortVersionString>0.4.1</sparkle:shortVersionString></item></channel></rss>' > "$current_format"

echo "appcast parsing reads Sparkle child elements"
if [[ "$(appcast_builds "$current_format")" == "6" ]] \
    && [[ "$(appcast_versions "$current_format")" == "0.4.1" ]] \
    && appcast_contains_build "$current_format" 6 \
    && appcast_contains_version "$current_format" 0.4.1; then
    pass "reads the format emitted by Sparkle 2.10.1"
else
    fail "reads the format emitted by Sparkle 2.10.1"
fi

legacy_format="$scratch/legacy-format.xml"
printf '%s\n' '<item sparkle:version="5" sparkle:shortVersionString="0.4.0" />' > "$legacy_format"

echo "appcast parsing retains attribute compatibility"
if [[ "$(appcast_builds "$legacy_format")" == "5" ]] \
    && [[ "$(appcast_versions "$legacy_format")" == "0.4.0" ]] \
    && appcast_contains_build "$legacy_format" 5 \
    && appcast_contains_version "$legacy_format" 0.4.0; then
    pass "reads legacy version attributes"
else
    fail "reads legacy version attributes"
fi

echo "appcast lookups reject a build or version that is absent"
# release-beta.sh relies on these failures to reject a duplicate publication
# and to decide whether the live feed has picked the new build up yet.
if appcast_contains_build "$current_format" 99; then
    fail "reports a missing build as absent"
elif appcast_contains_version "$current_format" 9.9.9; then
    fail "reports a missing version as absent"
elif appcast_contains_build "$legacy_format" 99; then
    fail "reports a missing legacy build as absent"
elif appcast_contains_version "$legacy_format" 9.9.9; then
    fail "reports a missing legacy version as absent"
else
    pass "reports a missing build or version as absent"
fi

echo "appcast lookups require a whole match"
# A prefix or substring match would let 0.4 satisfy the guard for 0.4.1.
if appcast_contains_build "$current_format" 61; then
    fail "rejects a build that only shares a prefix"
elif appcast_contains_version "$current_format" 0.4; then
    fail "rejects a version that only shares a prefix"
else
    pass "rejects a build or version that only shares a prefix"
fi

release_feed="$scratch/release-feed.xml"
printf '%s\n' '<rss><channel>' \
    '<item><sparkle:version>11</sparkle:version><sparkle:shortVersionString>0.4.51</sparkle:shortVersionString></item>' \
    '<item><sparkle:version>9</sparkle:version><sparkle:shortVersionString>0.4.4</sparkle:shortVersionString></item>' \
    '</channel></rss>' > "$release_feed"

echo "release ordering follows the internal build, independently of the display label"
if validate_appcast_release "$release_feed" 0.4.6 12; then
    pass "accepts build 12 after build 11 with the intended 0.4.6 label"
else
    fail "accepts build 12 after build 11 with the intended 0.4.6 label"
fi
for candidate_build in 10 11; do
    if validate_appcast_release "$release_feed" 0.4.6 "$candidate_build" 2>/dev/null; then
        fail "rejects non-increasing build $candidate_build"
    else
        pass "rejects non-increasing build $candidate_build"
    fi
done
if validate_appcast_release "$release_feed" 0.4.51 12 2>/dev/null; then
    fail "rejects a reused display version even with a new build"
else
    pass "rejects a reused display version even with a new build"
fi
if validate_appcast_release "$legacy_format" 0.4.1 6; then
    pass "validates ordering against a legacy feed"
else
    fail "validates ordering against a legacy feed"
fi

echo "arm64 releases require a hardware filter on their own item"
write_hardware_fixture() {
    cat > "$scratch/hardware.xml" <<EOF
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
<item><sparkle:version>14</sparkle:version><sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements></item>
<item><enclosure sparkle:version="15"/>$1</item>
</channel></rss>
EOF
}
# Keep build 15 in the recognized namespace while isolating requirement lookup.
write_hardware_fixture '<sparkle:hardwareRequirements xmlns:sparkle="https://sparkle-project.org/xml-namespaces/sparkle">arm64</sparkle:hardwareRequirements>'
if validate_arm64_appcast "$scratch/hardware.xml" 15; then
    pass "accepts the Sparkle prefix compatibility format on a recognized build"
else
    fail "accepts the Sparkle prefix compatibility format on a recognized build"
fi
write_hardware_fixture '<other:hardwareRequirements xmlns:other="https://example.invalid/sparkle">arm64</other:hardwareRequirements>'
if validate_arm64_appcast "$scratch/hardware.xml" 15 2>/dev/null; then
    fail "rejects an unrelated hardware tag on a recognized build"
else
    pass "rejects an unrelated hardware tag on a recognized build"
fi
# Literal-prefix compatibility is intentional and independent of URI lookup.
write_hardware_fixture '<sparkle:hardwareRequirements xmlns:sparkle="https://example.invalid/sparkle">arm64</sparkle:hardwareRequirements>'
if validate_arm64_appcast "$scratch/hardware.xml" 15; then
    pass "keeps literal-prefix compatibility separate from namespace validation"
else
    fail "keeps literal-prefix compatibility separate from namespace validation"
fi
write_hardware_fixture '<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>'
sed 's#http://www.andymatuschak.org/xml-namespaces/sparkle#https://example.invalid/sparkle#g' "$scratch/hardware.xml" > "$scratch/namespaced.xml"
if validate_arm64_appcast "$scratch/namespaced.xml" 15 2>/dev/null; then
    fail "rejects a build in an unrelated namespace"
else
    pass "rejects a build in an unrelated namespace"
fi
# Sparkle ignores an alternate prefix in the newer URI for this requirement.
# Keep the build itself in the recognized namespace so it cannot mask the error.
write_hardware_fixture '<sp:hardwareRequirements xmlns:sp="https://sparkle-project.org/xml-namespaces/sparkle">arm64</sp:hardwareRequirements>'
if validate_arm64_appcast "$scratch/hardware.xml" 15 2>/dev/null; then
    fail "rejects a hardware filter Sparkle does not recognize"
else
    pass "rejects a hardware filter Sparkle does not recognize"
fi
write_hardware_fixture '<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>'
if validate_arm64_appcast "$scratch/hardware.xml" 15; then
    pass "accepts arm64 on the requested build"
else
    fail "accepts arm64 on the requested build"
fi
for requirement in '' '<sparkle:hardwareRequirements>x86_64</sparkle:hardwareRequirements>' '<hardwareRequirements>arm64</hardwareRequirements>' '<sparkle:hardwareRequirements>x86_64</sparkle:hardwareRequirements><sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>'; do
    write_hardware_fixture "$requirement"
    if validate_arm64_appcast "$scratch/hardware.xml" 15 2>/dev/null; then
        fail "rejects missing, wrong or unnamespaced hardware requirement"
    else
        pass "rejects missing, wrong or unnamespaced hardware requirement"
    fi
done
write_hardware_fixture '<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>'
if validate_arm64_appcast "$scratch/hardware.xml" 16 2>/dev/null; then
    fail "rejects a missing build"
else
    pass "rejects a missing build"
fi
printf 'invalid XML' > "$scratch/hardware.xml"
if validate_arm64_appcast "$scratch/hardware.xml" 15 2>/dev/null; then
    fail "rejects malformed XML"
else
    pass "rejects malformed XML"
fi

echo "dry runs validate published ordering without merging production items"
curl_status=200
curl_exit=0
curl_body='<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item><sparkle:version>15</sparkle:version><sparkle:shortVersionString>0.5.2</sparkle:shortVersionString></item></channel></rss>'
curl_output="$scratch/prior.xml"
if prepare_appcast_input https://example.invalid/feed 0.5.3 15 true "$curl_output" "$scratch/input.xml" 2>/dev/null; then
    fail "dry run rejects an already published build"
else
    pass "dry run rejects an already published build"
fi
if prepare_appcast_input https://example.invalid/feed 0.5.2 16 true "$curl_output" "$scratch/input.xml" 2>/dev/null; then
    fail "dry run rejects an already published display version"
else
    pass "dry run rejects an already published display version"
fi
if prepare_appcast_input https://example.invalid/feed 0.5.3 16 true "$curl_output" "$scratch/input.xml" && [[ ! -e "$scratch/input.xml" ]]; then
    pass "dry run checks the feed without merging its items"
else
    fail "dry run checks the feed without merging its items"
fi
if prepare_appcast_input https://example.invalid/feed 0.5.3 16 false "$curl_output" "$scratch/input.xml" && cmp -s "$curl_output" "$scratch/input.xml"; then
    pass "publication retains compatible prior feed items"
else
    fail "publication retains compatible prior feed items"
fi

echo "publication requires the prior feed unless the first release is declared"
curl_status=404
curl_body='not found'
rm -f "$scratch/input.xml"
if error="$(prepare_appcast_input https://example.invalid/feed 0.5.3 16 false "$curl_output" "$scratch/input.xml" 2>&1)"; then
    fail "publication rejects a missing feed without BETTERTILE_FIRST_RELEASE"
elif [[ "$error" == *"BETTERTILE_FIRST_RELEASE=1"* && ! -e "$scratch/input.xml" ]]; then
    pass "publication rejects a missing feed without BETTERTILE_FIRST_RELEASE"
else
    fail "publication rejects a missing feed without BETTERTILE_FIRST_RELEASE"
fi
for value in 0 yes true; do
    if BETTERTILE_FIRST_RELEASE="$value" prepare_appcast_input https://example.invalid/feed 0.5.3 16 false "$curl_output" "$scratch/input.xml" 2>/dev/null; then
        fail "publication rejects BETTERTILE_FIRST_RELEASE=$value as a declaration"
    else
        pass "publication rejects BETTERTILE_FIRST_RELEASE=$value as a declaration"
    fi
done
if BETTERTILE_FIRST_RELEASE=1 prepare_appcast_input https://example.invalid/feed 0.1.0 2 false "$curl_output" "$scratch/input.xml" \
    && [[ ! -e "$scratch/input.xml" ]]; then
    pass "publication accepts a missing feed with BETTERTILE_FIRST_RELEASE=1"
else
    fail "publication accepts a missing feed with BETTERTILE_FIRST_RELEASE=1"
fi
if prepare_appcast_input https://example.invalid/feed 0.5.3 16 true "$curl_output" "$scratch/input.xml" \
    && [[ ! -e "$scratch/input.xml" ]]; then
    pass "dry run still accepts a missing feed without the declaration"
else
    fail "dry run still accepts a missing feed without the declaration"
fi
curl_status=200
curl_body='<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item><sparkle:version>15</sparkle:version><sparkle:shortVersionString>0.5.2</sparkle:shortVersionString></item></channel></rss>'
if BETTERTILE_FIRST_RELEASE=1 prepare_appcast_input https://example.invalid/feed 0.5.3 16 false "$curl_output" "$scratch/input.xml" 2>/dev/null; then
    fail "publication rejects BETTERTILE_FIRST_RELEASE=1 when a feed exists"
else
    pass "publication rejects BETTERTILE_FIRST_RELEASE=1 when a feed exists"
fi

echo "publication keeps every prior feed item"
feed_item() {
    printf '<item><sparkle:version>%s</sparkle:version><enclosure url="https://example.invalid/%s.dmg" sparkle:edSignature="sig"/></item>\n' "$1" "$2"
}
write_feed() {
    local path="$1"
    shift
    {
        echo '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>'
        printf '%s\n' "$@"
        echo '</channel></rss>'
    } > "$path"
}
# Build 15 stands for the last universal release that Intel Macs still need.
write_feed "$scratch/prior-feed.xml" "$(feed_item 16 v16)" "$(feed_item 15 v15-universal)" "$(feed_item 14 v14)"
write_feed "$scratch/kept.xml" "$(feed_item 17 v17)" "$(feed_item 16 v16)" "$(feed_item 15 v15-universal)" "$(feed_item 14 v14)"
if validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/kept.xml" 17; then
    pass "accepts a generated feed that keeps every prior build"
else
    fail "accepts a generated feed that keeps every prior build"
fi
write_feed "$scratch/dropped.xml" "$(feed_item 17 v17)" "$(feed_item 16 v16)" "$(feed_item 14 v14)"
if error="$(validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/dropped.xml" 17 2>&1)"; then
    fail "rejects a generated feed that drops prior build 15"
elif [[ "$error" == *"build 15"* || "$error" == *"plus the new one, found 3"* ]]; then
    pass "rejects a generated feed that drops prior build 15"
else
    fail "rejects a generated feed that drops prior build 15"
fi
write_feed "$scratch/new-only.xml" "$(feed_item 17 v17)"
if validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/new-only.xml" 17 2>/dev/null; then
    fail "rejects a generated feed that holds only the new build"
else
    pass "rejects a generated feed that holds only the new build"
fi
write_feed "$scratch/moved.xml" "$(feed_item 17 v17)" "$(feed_item 16 v16)" "$(feed_item 15 v15-other)" "$(feed_item 14 v14)"
if error="$(validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/moved.xml" 17 2>&1)"; then
    fail "rejects a changed download URL for a prior build"
elif [[ "$error" == *"build 15"* ]]; then
    pass "rejects a changed download URL for a prior build"
else
    fail "rejects a changed download URL for a prior build"
fi
if validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/prior-feed.xml" 17 2>/dev/null; then
    fail "rejects a generated feed without the new build"
else
    pass "rejects a generated feed without the new build"
fi
write_feed "$scratch/duplicate.xml" "$(feed_item 17 v17)" "$(feed_item 16 v16)" "$(feed_item 16 v16)" "$(feed_item 15 v15-universal)" "$(feed_item 14 v14)"
if validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/duplicate.xml" 17 2>/dev/null; then
    fail "rejects a duplicated prior build"
else
    pass "rejects a duplicated prior build"
fi
# Older items carry the build on the enclosure. They are read, and they must stay
# exactly as published; a rewrite into another form fails closed.
legacy_item='<item><enclosure url="https://example.invalid/v5.dmg" sparkle:version="5" sparkle:edSignature="sig"/></item>'
write_feed "$scratch/legacy-prior.xml" "$legacy_item"
write_feed "$scratch/legacy-kept.xml" "$(feed_item 17 v17)" "$legacy_item"
if validate_appcast_retains_prior "$scratch/legacy-prior.xml" "$scratch/legacy-kept.xml" 17; then
    pass "reads and keeps a legacy prior item"
else
    fail "reads and keeps a legacy prior item"
fi
write_feed "$scratch/legacy-rewritten.xml" "$(feed_item 17 v17)" "$(feed_item 5 v5)"
if validate_appcast_retains_prior "$scratch/legacy-prior.xml" "$scratch/legacy-rewritten.xml" 17 2>/dev/null; then
    fail "rejects a legacy prior item rewritten into another form"
else
    pass "rejects a legacy prior item rewritten into another form"
fi
# Builds are read from the XML, so a single-line feed is read in full.
printf '%s\n' '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item><sparkle:version>15</sparkle:version><enclosure url="https://example.invalid/v15-universal.dmg" sparkle:edSignature="sig"/></item><item><sparkle:version>14</sparkle:version><enclosure url="https://example.invalid/v14.dmg" sparkle:edSignature="sig"/></item></channel></rss>' > "$scratch/one-line.xml"
write_feed "$scratch/one-line-kept.xml" "$(feed_item 17 v17)" "$(feed_item 15 v15-universal)" "$(feed_item 14 v14)"
if validate_appcast_retains_prior "$scratch/one-line.xml" "$scratch/one-line-kept.xml" 17; then
    pass "reads every item of a single-line prior feed"
else
    fail "reads every item of a single-line prior feed"
fi
# Another prefix for the same Sparkle namespace is read the same way.
su_item='<item><su:version>15</su:version><enclosure url="https://example.invalid/v15-universal.dmg" su:edSignature="sig"/></item>'
printf '%s\n' "<rss xmlns:su=\"https://sparkle-project.org/xml-namespaces/sparkle\"><channel>$su_item</channel></rss>" > "$scratch/su-prior.xml"
printf '%s\n' "<rss xmlns:su=\"https://sparkle-project.org/xml-namespaces/sparkle\"><channel><item><su:version>17</su:version><enclosure url=\"https://example.invalid/v17.dmg\" su:edSignature=\"sig\"/></item>$su_item</channel></rss>" > "$scratch/su-kept.xml"
if validate_appcast_retains_prior "$scratch/su-prior.xml" "$scratch/su-kept.xml" 17; then
    pass "reads a prior feed that uses another Sparkle prefix"
else
    fail "reads a prior feed that uses another Sparkle prefix"
fi
printf '%s\n' '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item><enclosure url="https://example.invalid/x.dmg"/></item></channel></rss>' > "$scratch/no-build.xml"
if error="$(validate_appcast_retains_prior "$scratch/no-build.xml" "$scratch/kept.xml" 17 2>&1)"; then
    fail "rejects a prior item without a readable build"
elif [[ "$error" == *"no readable build"* ]]; then
    pass "rejects a prior item without a readable build"
else
    fail "rejects a prior item without a readable build"
fi
# An empty but well-formed prior feed would publish the new item alone.
printf '%s\n' '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel></channel></rss>' > "$scratch/empty.xml"
write_feed "$scratch/only-new.xml" "$(feed_item 17 v17)"
if error="$(validate_appcast_retains_prior "$scratch/empty.xml" "$scratch/only-new.xml" 17 2>&1)"; then
    fail "rejects an empty prior feed"
elif [[ "$error" == *"no items"* ]]; then
    pass "rejects an empty prior feed"
else
    fail "rejects an empty prior feed"
fi
# A retained item must keep everything a client uses, not only its URL.
hardware_item='<item><sparkle:version>15</sparkle:version><sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements><enclosure url="https://example.invalid/v15-universal.dmg" sparkle:edSignature="sig"/></item>'
write_feed "$scratch/arm64-15.xml" "$(feed_item 17 v17)" "$(feed_item 16 v16)" "$hardware_item" "$(feed_item 14 v14)"
if error="$(validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/arm64-15.xml" 17 2>&1)"; then
    fail "rejects a hardware requirement added to the universal build"
elif [[ "$error" == *"build 15"* ]]; then
    pass "rejects a hardware requirement added to the universal build"
else
    fail "rejects a hardware requirement added to the universal build"
fi
resigned_item='<item><sparkle:version>15</sparkle:version><enclosure url="https://example.invalid/v15-universal.dmg" sparkle:edSignature="other"/></item>'
write_feed "$scratch/resigned.xml" "$(feed_item 17 v17)" "$(feed_item 16 v16)" "$resigned_item" "$(feed_item 14 v14)"
if validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/resigned.xml" 17 2>/dev/null; then
    fail "rejects a changed signature for a prior build"
else
    pass "rejects a changed signature for a prior build"
fi
resized_item='<item><sparkle:version>15</sparkle:version><enclosure url="https://example.invalid/v15-universal.dmg" length="9" sparkle:edSignature="sig"/></item>'
write_feed "$scratch/resized.xml" "$(feed_item 17 v17)" "$(feed_item 16 v16)" "$resized_item" "$(feed_item 14 v14)"
if validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/resized.xml" 17 2>/dev/null; then
    fail "rejects a changed length for a prior build"
else
    pass "rejects a changed length for a prior build"
fi
nourl_prior='<item><sparkle:version>15</sparkle:version><enclosure sparkle:edSignature="sig"/></item>'
write_feed "$scratch/nourl-prior.xml" "$nourl_prior"
write_feed "$scratch/nourl-kept.xml" "$(feed_item 17 v17)" "$nourl_prior"
if validate_appcast_retains_prior "$scratch/nourl-prior.xml" "$scratch/nourl-kept.xml" 17 2>/dev/null; then
    fail "rejects a prior item without a download URL"
else
    pass "rejects a prior item without a download URL"
fi

unqualified_item='<item><sparkle:version>15</sparkle:version><enclosure url="https://example.invalid/v15-universal.dmg" edSignature="sig"/></item>'
write_feed "$scratch/unqualified.xml" "$(feed_item 17 v17)" "$(feed_item 16 v16)" "$unqualified_item" "$(feed_item 14 v14)"
if validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/unqualified.xml" 17 2>/dev/null; then
    fail "rejects a signature that lost its Sparkle namespace"
else
    pass "rejects a signature that lost its Sparkle namespace"
fi
minimum_item='<item><sparkle:version>15</sparkle:version><sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion><enclosure url="https://example.invalid/v15-universal.dmg" sparkle:edSignature="sig"/></item>'
write_feed "$scratch/minimum.xml" "$(feed_item 17 v17)" "$(feed_item 16 v16)" "$minimum_item" "$(feed_item 14 v14)"
if validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/minimum.xml" 17 2>/dev/null; then
    fail "rejects a changed minimum system version for a prior build"
else
    pass "rejects a changed minimum system version for a prior build"
fi
if error="$(validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/kept.xml" 16 2>&1)"; then
    fail "rejects a new build that is not newer than every published build"
elif [[ "$error" == *"not newer"* ]]; then
    pass "rejects a new build that is not newer than every published build"
else
    fail "rejects a new build that is not newer than every published build"
fi

write_feed "$scratch/extra.xml" "$(feed_item 99 v99)" "$(feed_item 17 v17)" "$(feed_item 16 v16)" "$(feed_item 15 v15-universal)" "$(feed_item 14 v14)"
if error="$(validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/extra.xml" 17 2>&1)"; then
    fail "rejects an extra item in the generated feed"
elif [[ "$error" == *"plus the new one"* ]]; then
    pass "rejects an extra item in the generated feed"
else
    fail "rejects an extra item in the generated feed"
fi

# Identical item text under a root that binds the prefix to another namespace
# would make Sparkle ignore the signature and requirements.
{
    # The selector accepts this URI, but Sparkle 2.10.1 recognises only the
    # andymatuschak.org one, so only the namespace comparison can catch it.
    echo '<rss xmlns:sparkle="https://sparkle-project.org/xml-namespaces/sparkle"><channel>'
    printf '%s\n' "$(feed_item 17 v17)" "$(feed_item 16 v16)" "$(feed_item 15 v15-universal)" "$(feed_item 14 v14)"
    echo '</channel></rss>'
} > "$scratch/rebound.xml"
if validate_appcast_retains_prior "$scratch/prior-feed.xml" "$scratch/rebound.xml" 17 2>/dev/null; then
    fail "rejects a root that rebinds the Sparkle prefix"
else
    pass "rejects a root that rebinds the Sparkle prefix"
fi

echo "publication keeps the last universal build for Intel Macs"
if validate_appcast_keeps_universal "$scratch/kept.xml" 15; then
    pass "accepts a feed that keeps build 15 without a hardware requirement"
else
    fail "accepts a feed that keeps build 15 without a hardware requirement"
fi
if validate_appcast_keeps_universal "$scratch/dropped.xml" 15 2>/dev/null; then
    fail "rejects a feed without build 15"
else
    pass "rejects a feed without build 15"
fi
if validate_appcast_keeps_universal "$scratch/arm64-15.xml" 15 2>/dev/null; then
    fail "rejects build 15 with a hardware requirement"
else
    pass "rejects build 15 with a hardware requirement"
fi

echo "publication rejects an empty prior feed before staging it"
curl_status=200
curl_exit=0
curl_body='<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel></channel></rss>'
curl_output="$scratch/prior.xml"
rm -f "$scratch/input.xml"
if error="$(prepare_appcast_input https://example.invalid/feed 0.5.3 16 false "$curl_output" "$scratch/input.xml" 2>&1)"; then
    fail "publication rejects an empty feed"
elif [[ "$error" == *"no items"* && ! -e "$scratch/input.xml" ]]; then
    pass "publication rejects an empty feed"
else
    fail "publication rejects an empty feed"
fi
if prepare_appcast_input https://example.invalid/feed 0.5.3 16 true "$curl_output" "$scratch/input.xml" 2>/dev/null; then
    pass "dry run still accepts an empty feed"
else
    fail "dry run still accepts an empty feed"
fi

if [[ "$failures" -eq 0 ]]; then
    echo "release appcast tests passed"
else
    echo "release appcast tests failed: $failures" >&2
    exit 1
fi
