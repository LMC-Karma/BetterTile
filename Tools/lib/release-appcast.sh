#!/bin/bash

fetch_existing_appcast() {
    local feed_url="$1"
    local output_path="$2"
    local appcast_status

    if ! appcast_status="$(curl --silent --show-error --location \
        --output "$output_path" --write-out '%{http_code}' "$feed_url")"; then
        echo "Unable to read the existing appcast at $feed_url." >&2
        return 1
    fi
    case "$appcast_status" in
        200) ;;
        404) rm -f "$output_path" ;;
        *)
            echo "Unexpected HTTP $appcast_status while reading $feed_url." >&2
            return 1
            ;;
    esac
}

appcast_builds() {
    sed -n \
        -e 's/.*sparkle:version="\([0-9][0-9]*\)".*/\1/p' \
        -e 's#.*<sparkle:version>\([0-9][0-9]*\)</sparkle:version>.*#\1#p' \
        "$1"
}

appcast_versions() {
    sed -n \
        -e 's/.*sparkle:shortVersionString="\([0-9][0-9.]*\)".*/\1/p' \
        -e 's#.*<sparkle:shortVersionString>\([0-9][0-9.]*\)</sparkle:shortVersionString>.*#\1#p' \
        "$1"
}

appcast_contains_build() {
    local build
    while IFS= read -r build; do
        [[ "$build" == "$2" ]] && return 0
    done < <(appcast_builds "$1")
    return 1
}

appcast_contains_version() {
    local version
    while IFS= read -r version; do
        [[ "$version" == "$2" ]] && return 0
    done < <(appcast_versions "$1")
    return 1
}

# Sparkle orders updates by CFBundleVersion. The marketing version is a
# unique display label and need not sort numerically after older labels.
validate_appcast_release() {
    local appcast="$1" version="$2" project_build="$3"
    local newest_feed_build
    newest_feed_build="$(appcast_builds "$appcast" | sort -n | tail -1)"
    if [[ -n "$newest_feed_build" && "$project_build" -le "$newest_feed_build" ]]; then
        echo "Project build $project_build must be newer than appcast build $newest_feed_build." >&2
        return 1
    fi
    if appcast_contains_version "$appcast" "$version"; then
        echo "Version $version already exists in the appcast." >&2
        return 1
    fi
    return 0
}

# Sparkle 2.10.1 infers this from the executable. Fail closed if generation or
# reuse of an existing item ever loses the requirement for this exact build.
validate_arm64_appcast() {
    local appcast="$1" build="$2" count
    [[ "$build" =~ ^[1-9][0-9]*$ ]] || return 1
    local ns="(namespace-uri()='http://www.andymatuschak.org/xml-namespaces/sparkle' or namespace-uri()='https://sparkle-project.org/xml-namespaces/sparkle')"
    local item="/rss/channel/item[*[local-name()='version' and $ns and text()='$build'] or enclosure/@*[local-name()='version' and $ns and .='$build']]"
    count="$(xmllint --nonet --xpath "count($item)" "$appcast")" || return 1
    [[ "$count" == 1 ]] || {
        echo "Appcast must contain exactly one item for build $build." >&2
        return 1
    }
    local requirement="$item/*[(local-name()='hardwareRequirements' and namespace-uri()='http://www.andymatuschak.org/xml-namespaces/sparkle') or name()='sparkle:hardwareRequirements']"
    count="$(xmllint --nonet --xpath "count($requirement)" "$appcast")" || return 1
    local hardware
    hardware="$(xmllint --nonet --xpath "normalize-space($requirement)" "$appcast")" || return 1
    [[ "$count" == 1 && "$hardware" == arm64 ]] || {
        echo "Appcast build $build must require arm64 hardware." >&2
        return 1
    }
}

SPARKLE_NAMESPACE_TEST="(namespace-uri()='http://www.andymatuschak.org/xml-namespaces/sparkle' or namespace-uri()='https://sparkle-project.org/xml-namespaces/sparkle')"

# Select the items for one build. Sparkle 2.10.1 writes the build as a child
# element; older feeds put it on the enclosure as an attribute.
appcast_build_item_xpath() {
    local ns="$SPARKLE_NAMESPACE_TEST"
    printf '%s' "/rss/channel/item[*[local-name()='version' and $ns and text()='$1'] or enclosure/@*[local-name()='version' and $ns and .='$1']]"
}

# Prints the build of item N (1-based), read from the XML with any namespace
# prefix, from the child element or else the enclosure attribute.
appcast_item_build() {
    local ns="$SPARKLE_NAMESPACE_TEST" item="/rss/channel/item[$2]"
    xmllint --nonet --xpath "normalize-space(($item/*[local-name()='version' and $ns] | $item/enclosure/@*[local-name()='version' and $ns])[1])" "$1"
}

# A publication replaces the whole public feed. Fail before publication if the
# fetched feed is empty or unreadable, or if the generated feed dropped or
# changed a prior item, for example the last universal build that Intel Macs
# still need.
validate_appcast_retains_prior() {
    local prior="$1" generated="$2" new_build="$3"
    local prior_items index build builds="" distinct item count prior_xml generated_xml
    local prior_namespaces generated_namespaces
    [[ "$new_build" =~ ^[1-9][0-9]*$ ]] || return 1
    prior_items="$(xmllint --nonet --xpath 'count(/rss/channel/item)' "$prior")" || return 1
    [[ "$prior_items" =~ ^[1-9][0-9]*$ ]] || {
        echo "The prior appcast has no items; publishing would drop every earlier update." >&2
        return 1
    }
    for ((index = 1; index <= prior_items; index++)); do
        build="$(appcast_item_build "$prior" "$index")" || return 1
        [[ "$build" =~ ^[1-9][0-9]*$ ]] || {
            echo "Prior appcast item $index has no readable build number." >&2
            return 1
        }
        (( new_build > build )) || {
            echo "Build $new_build is not newer than published build $build." >&2
            return 1
        }
        builds="$builds $build"
    done
    distinct="$(printf '%s\n' $builds | sort -u | grep -c .)"
    [[ "$distinct" == "$prior_items" ]] || {
        echo "The prior appcast lists a build more than once." >&2
        return 1
    }
    count="$(xmllint --nonet --xpath 'count(/rss/channel/item)' "$generated")" || return 1
    [[ "$count" == $((prior_items + 1)) ]] || {
        echo "Generated appcast must hold the $prior_items published items plus the new one, found $count." >&2
        return 1
    }
    for build in $builds $new_build; do
        item="$(appcast_build_item_xpath "$build")"
        count="$(xmllint --nonet --xpath "count($item)" "$generated")" || return 1
        [[ "$count" == 1 ]] || {
            echo "Generated appcast must contain exactly one item for build $build, found $count." >&2
            return 1
        }
        [[ "$build" == "$new_build" ]] && continue
        # Sparkle copies published items unchanged when their archives are not
        # staged, so each retained item must be identical to the published one:
        # download, length, signature, namespaces, hardware and OS requirements.
        # The item text alone omits namespace bindings inherited from <rss>,
        # so the in-scope bindings are compared too.
        prior_xml="$(xmllint --nonet --xpath "$item" "$prior")" || return 1
        generated_xml="$(xmllint --nonet --xpath "$item" "$generated")" || return 1
        prior_namespaces="$(xmllint --nonet --xpath "$item/namespace::*" "$prior")" || {
            echo "Cannot read the namespaces of published build $build." >&2
            return 1
        }
        generated_namespaces="$(xmllint --nonet --xpath "$item/namespace::*" "$generated")" || {
            echo "Cannot read the namespaces of generated build $build." >&2
            return 1
        }
        prior_xml="$prior_xml$(printf '%s\n' "$prior_namespaces" | sort)"
        generated_xml="$generated_xml$(printf '%s\n' "$generated_namespaces" | sort)"
        [[ -n "$(xmllint --nonet --xpath "string($item/enclosure/@url)" "$prior")" \
            && "$generated_xml" == "$prior_xml" ]] || {
            echo "Generated appcast changed published build $build; its item and its namespace bindings must stay identical." >&2
            return 1
        }
    done
}

# The last universal build must stay in the feed without a hardware filter, so
# Intel Macs on older builds are still offered it. This holds even if the
# fetched prior feed was stale.
validate_appcast_keeps_universal() {
    local generated="$1" build="$2" item count requirements
    item="$(appcast_build_item_xpath "$build")"
    count="$(xmllint --nonet --xpath "count($item)" "$generated")" || return 1
    requirements="$(xmllint --nonet --xpath "count($item/*[local-name()='hardwareRequirements'])" "$generated")" || return 1
    [[ "$count" == 1 && "$requirements" == 0 ]] || {
        echo "Generated appcast must keep universal build $build once, without a hardware requirement (found $count item(s), $requirements requirement(s))." >&2
        return 1
    }
}

# Validate published ordering in both modes. Dry runs sign with a disposable
# key, so their generated feed must not merge production entries.
#
# A publication without a prior feed would replace the public feed with the
# new item alone. Accept that only when the operator declares the first
# release with BETTERTILE_FIRST_RELEASE=1, and reject the declaration when a
# feed exists, so a leftover variable cannot hide a later missing feed.
prepare_appcast_input() {
    local feed_url="$1" version="$2" build="$3" dry_run="$4"
    local existing_path="$5" input_path="$6"
    local first_release="${BETTERTILE_FIRST_RELEASE:-}"
    fetch_existing_appcast "$feed_url" "$existing_path" || return 1
    if [[ "$dry_run" == false ]]; then
        if [[ ! -f "$existing_path" && "$first_release" != 1 ]]; then
            echo "No appcast exists at $feed_url." >&2
            echo "Publishing now would drop every earlier update from the public feed." >&2
            echo "Set BETTERTILE_FIRST_RELEASE=1 only for the first release." >&2
            return 1
        fi
        if [[ -f "$existing_path" && -n "$first_release" ]]; then
            echo "BETTERTILE_FIRST_RELEASE is set, but an appcast exists at $feed_url." >&2
            echo "Unset it; only the first release may publish without a prior feed." >&2
            return 1
        fi
    fi
    if [[ -f "$existing_path" && "$dry_run" == false ]]; then
        local items
        items="$(xmllint --nonet --xpath 'count(/rss/channel/item)' "$existing_path" 2>/dev/null)" || items=0
        [[ "$items" =~ ^[1-9][0-9]*$ ]] || {
            echo "The appcast at $feed_url has no items; publishing would drop every earlier update." >&2
            return 1
        }
    fi
    if [[ -f "$existing_path" ]]; then
        validate_appcast_release "$existing_path" "$version" "$build" || return 1
        if [[ "$dry_run" == false ]]; then
            cp "$existing_path" "$input_path" || return 1
        fi
    fi
}
