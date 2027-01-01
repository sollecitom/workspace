#!/usr/bin/env bash
# Checks how the workspace update picks a Java base image digest, with the registry calls stubbed.
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
cd "$sandbox"
workspace_root="$sandbox"
source "$scripts/jdk-version.sh"
source <(sed -n '/^iso_time()/,/^}/p; /^append_workspace_event()/,/^}/p; /^report_held_release()/,/^}/p; /^recorded_base_image_digests()/,/^}/p; /^record_base_image_digest()/,/^}/p; /^active_release_age_override()/,/^}/p; /^adoptable_image_reference()/,/^}/p' "$scripts/workspace.sh")

minimum_base_image_age_days=7
base_image_digests_file_name="base-image-digests.txt"
release_age_overrides_file="$sandbox/overrides.txt"
workspace_events_file="$sandbox/events"
day=$(( 24 * 60 * 60 ))
now=$(date -u +%s)
old="sha256:$(printf 'a%.0s' {1..64})"
young="sha256:$(printf 'b%.0s' {1..64})"
current="sha256:$(printf 'c%.0s' {1..64})"
pinned="example/java:25-base@sha256:$(printf 'd%.0s' {1..64})"

# The registry stubs: the tag's current digest, and the push time Docker Hub reports for it.
current_digest="$current"
current_push="$(( now - day ))"
resolve_image_reference() { printf '%s:%s@%s\n' "$1" "$2" "$current_digest"; }
docker_hub_push_epoch_seconds() { printf '%s\n' "$current_push"; }

fail() { echo "FAILED: $1" >&2; exit 1; }
records() { printf '25-base %s %s x\n' "$@" > "$base_image_digests_file_name"; }

# The newest digest carried for the minimum age is pinned, not a newer, younger one.
records "$old" "$(( now - 10 * day ))" "$young" "$(( now - 2 * day ))"
[ "$(adoptable_image_reference example/java 25-base "$pinned" 2>/dev/null)" = "example/java:25-base@$old" ] || fail "old enough digest"
grep -q "^25-base $current $current_push " "$base_image_digests_file_name" || fail "the current digest is recorded with Docker Hub's push time"

# With no digest old enough, the current pin stays, and each digest held back is named.
records "$young" "$(( now - 2 * day ))"
held=$(adoptable_image_reference example/java 25-base "$pinned" 2>&1 >/dev/null)
[ "$(adoptable_image_reference example/java 25-base "$pinned" 2>/dev/null)" = "$pinned" ] || fail "nothing old enough keeps the pin"
case "$held" in *"Holding back Java image example/java:25-base@$young until"*) ;; *) fail "a held digest is named" ;; esac
grep -q "^Holding back Java image example/java:25-base@$young until" "$workspace_events_file" || fail "a held digest reaches the update summary"
case "$held" in *"@$young until "*"; minimum release age 7 days); to take it now, run \`just update-workspace --skip-jvm-release-age\`"*) ;; *) fail "a digest held back for its age says how to take it now: $held" ;; esac
grep -q "@$young until .*; to take it now, run \`just update-workspace --skip-jvm-release-age\`\$" "$workspace_events_file" || fail "how to take it now reaches the update summary"

# --skip-jvm-release-age pins the newest digest whatever its age, saying so; a malformed override still fails.
records "$old" "$(( now - 10 * day ))" "$young" "$(( now - 2 * day ))"
[ "$(WORKSPACE_SKIP_JVM_RELEASE_AGE=1 adoptable_image_reference example/java 25-base "$pinned" 2>/dev/null)" = "example/java:25-base@$current" ] || fail "the flag pins the newest digest"
allowed=$(WORKSPACE_SKIP_JVM_RELEASE_AGE=1 adoptable_image_reference example/java 25-base "$pinned" 2>&1 >/dev/null)
case "$allowed" in *"Allowing Java image example/java:25-base@$young before its minimum release age: --skip-jvm-release-age"*) ;; *) fail "a digest the flag allows is reported: $allowed" ;; esac
case "$allowed" in *"Holding back"*) fail "the flag holds no digest back for its age: $allowed" ;; esac
printf 'image example/java:25-base %s someday\n' "$young" > "$release_age_overrides_file"
if ( WORKSPACE_SKIP_JVM_RELEASE_AGE=1 adoptable_image_reference example/java 25-base "$pinned" >/dev/null 2>&1 ); then fail "a malformed override fails with the flag too"; fi
rm "$release_age_overrides_file"

# A push time Docker Hub doesn't give as a number counts as first seen now, so the digest waits.
rm "$base_image_digests_file_name"
current_push="not a time"
[ "$(adoptable_image_reference example/java 25-base "$pinned" 2>/dev/null)" = "$pinned" ] || fail "an unreadable push time holds the digest"
current_push="$(( now - day ))"

# An unexpired override allows a young digest; an expired one doesn't.
records "$young" "$(( now - 2 * day ))"
printf 'image example/java:25-base %s 2999-01-01 urgent base-OS fix\n' "$young" > "$release_age_overrides_file"
[ "$(adoptable_image_reference example/java 25-base "$pinned" 2>/dev/null)" = "example/java:25-base@$young" ] || fail "an unexpired override"
records "$young" "$(( now - 2 * day ))"
printf 'image example/java:25-base %s 2000-01-01 urgent base-OS fix\n' "$young" > "$release_age_overrides_file"
[ "$(adoptable_image_reference example/java 25-base "$pinned" 2>/dev/null)" = "$pinned" ] || fail "an expired override"
rm "$release_age_overrides_file"

# A pin an expired override allowed is kept while it is young, rather than moving back to an older digest.
records "$old" "$(( now - 10 * day ))" "$young" "$(( now - 2 * day ))"
printf 'image example/java:25-base %s 2000-01-01 urgent base-OS fix\n' "$young" > "$release_age_overrides_file"
[ "$(adoptable_image_reference example/java 25-base "example/java:25-base@$young" 2>/dev/null)" = "example/java:25-base@$young" ] || fail "an expired override's young pin moves back"
rm "$release_age_overrides_file"

# A malformed record or override fails instead of deciding the pin.
printf '25-base not-a-digest 1\n' > "$base_image_digests_file_name"
if ( adoptable_image_reference example/java 25-base "$pinned" >/dev/null 2>&1 ); then fail "a malformed record"; fi
records "$old" "$(( now - 10 * day ))"
printf 'image example/java:25-base %s someday\n' "$young" > "$release_age_overrides_file"
if ( adoptable_image_reference example/java 25-base "$pinned" >/dev/null 2>&1 ); then fail "a malformed override"; fi
rm "$release_age_overrides_file"

# A failed digest lookup exits.
resolve_image_reference() { exit 1; }
if ( adoptable_image_reference example/java 25-base "$pinned" >/dev/null 2>&1 ); then fail "a failed digest lookup"; fi

# The image follows the JDK version: the tag pinned is <JDK version>-<variant>, read from the repo's daemon file.
source <(sed -n '/^property_value()/,/^}/p; /^set_property_value()/,/^}/p; /^clear_workspace_events()/,/^}/p; /^reset_base_image_state()/,/^}/p; /^prepare_base_image_policy()/,/^}/p; /^jdk_candidate_image_hold()/,/^}/p' "$scripts/workspace.sh")
resolve_image_reference() { printf '%s:%s@%s\n' "$1" "$2" "$current_digest"; }
base_image_updates_supported() { return 0; }
resolve_tag_for_major() { case "$3" in 25|27) printf '%s-%s\n' "$3" "$2" ;; esac; }
jdk_candidate=""
start_dir="$sandbox"
mkdir -p service/gradle
cd service
printf 'toolchainVendor=ADOPTIUM\ntoolchainVersion=27\n' > gradle/gradle-daemon-jvm.properties
printf 'dockerBaseImageRepository=example/java\ndockerBaseImageVariant=base\ndockerBaseImageParam=%s\n' "$pinned" > gradle.properties
printf '27-base %s %s x\n' "$old" "$(( now - 10 * day ))" > "$base_image_digests_file_name"
prepare_base_image_policy service 2>/dev/null
grep -qx "dockerBaseImageParam=example/java:27-base@$old" gradle.properties || fail "the pinned tag follows the JDK version: $(cat gradle.properties)"

# A leftover dockerBaseImageMajor stops the update, saying the image follows the JDK version.
printf 'dockerBaseImageMajor=25\n' >> gradle.properties
refusal=$( (prepare_base_image_policy service) 2>&1 ) && fail "a leftover dockerBaseImageMajor stops the update"
case "$refusal" in *"dockerBaseImageMajor in "*" is removed: the image follows the JDK version in gradle/gradle-daemon-jvm.properties"*) ;; *) fail "a leftover dockerBaseImageMajor is named: $refusal" ;; esac
sed -i '' '/^dockerBaseImageMajor=/d' gradle.properties
cd "$sandbox"

# A candidate major whose tag has no digest the service may pin yet holds the move back, though the pin function falls back to the reference already pinned;
# one old enough, or allowed by an unexpired override, doesn't.
printf 'dockerBaseImageRepository=example/java\ndockerBaseImageVariant=base\ndockerBaseImageParam=%s\n' "$pinned" > service/gradle.properties
current_digest="$young"
current_push="$(( now - 2 * day ))"
rm -f service/"$base_image_digests_file_name"
hold=$(jdk_candidate_image_hold service 27)
case "$hold" in "service has no example/java:27-base digest it may pin yet"*) ;; *) fail "a candidate tag with no digest it may pin holds the move: '$hold'" ;; esac
case "$hold" in *"; to take it now, run \`just update-workspace --skip-jvm-release-age\`") ;; *) fail "a candidate tag held for its digests' age says how to take it now: '$hold'" ;; esac
[ -z "$(WORKSPACE_SKIP_JVM_RELEASE_AGE=1 jdk_candidate_image_hold service 27)" ] || fail "the flag lets the candidate's young digest be pinned"
resolve_image_reference() { exit 1; }
hold=$(jdk_candidate_image_hold service 27)
[ "$hold" = "service's example/java:27-base digests can't be read" ] || fail "a tag whose digests can't be read holds the move, with no word of the flag: '$hold'"
resolve_image_reference() { printf '%s:%s@%s\n' "$1" "$2" "$current_digest"; }
printf 'image example/java:27-base %s 2999-01-01 the owner moves now\n' "$young" > "$release_age_overrides_file"
[ -z "$(jdk_candidate_image_hold service 27)" ] || fail "an override lets the candidate's young digest be pinned"
rm "$release_age_overrides_file"
printf '27-base %s %s x\n' "$old" "$(( now - 10 * day ))" > service/"$base_image_digests_file_name"
[ -z "$(jdk_candidate_image_hold service 27)" ] || fail "an old enough digest lets the service move"
[ -n "$(jdk_candidate_image_hold service 26)" ] || fail "a major with no tag holds the move"
printf 'jdk 27 jdk-27.0.1.1+4 2999-01-01 a JDK override sits beside the image ones\n' > "$release_age_overrides_file"
[ "$(cd service && adoptable_image_reference example/java 27-base "$pinned" 2>/dev/null)" = "example/java:27-base@$old" ] || fail "a jdk override line doesn't break the image overrides"
rm "$release_age_overrides_file"

echo "base image digest selection: all checks passed"
