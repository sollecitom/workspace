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

# Under a JVM minimum release age of seven days, unless a check says otherwise.
export WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$(( 7 * 24 * 60 * 60 ))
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
held_line=$(printf '%s\n' "$held" | grep -F "@$young ")
[ "$held_line" = "Holding back Java image example/java:25-base@$young until $(release_age_until_time $(( now - 2 * day + 7 * day ))) (first carried $(release_age_utc_time $(( now - 2 * day ))); minimum release age 7d); to take it now, add --skip-release-age-for=example/java" ] \
    || fail "a digest held back for its age says until when and how to take it now: $held"
grep -qxF "$held_line" "$workspace_events_file" || fail "how to take it now reaches the update summary"

# --skip-release-age-for=<the image's repository> pins the newest digest whatever its age, saying so, also in the update summary; a malformed override still
# fails; another name lifts nothing.
records "$old" "$(( now - 10 * day ))" "$young" "$(( now - 2 * day ))"
[ "$(WORKSPACE_SKIP_RELEASE_AGE_FOR=example/java adoptable_image_reference example/java 25-base "$pinned" 2>/dev/null)" = "example/java:25-base@$current" ] || fail "the name pins the newest digest"
: > "$workspace_events_file"
allowed=$(WORKSPACE_SKIP_RELEASE_AGE_FOR=example/java adoptable_image_reference example/java 25-base "$pinned" 2>&1 >/dev/null)
case "$allowed" in *"Allowing Java image example/java:25-base@$current before its minimum release age: --skip-release-age-for=example/java"*) ;; *) fail "the digest the name lets in is reported: $allowed" ;; esac
case "$allowed" in *"Holding back"*|*"@$young before"*) fail "the name holds no digest back for its age, and reports only the digest pinned: $allowed" ;; esac
grep -qx "Allowing Java image example/java:25-base@$current before its minimum release age: --skip-release-age-for=example/java" "$workspace_events_file" || fail "the digest the name lets in reaches the update summary"
case "$(WORKSPACE_SKIP_RELEASE_AGE_FOR=example/java adoptable_image_reference example/java 25-base "example/java:25-base@$current" 2>&1 >/dev/null)" in *"Allowing"*) fail "a digest already pinned isn't reported let in again" ;; esac
[ "$(WORKSPACE_SKIP_RELEASE_AGE_FOR=jdk,eclipse-temurin adoptable_image_reference example/java 25-base "$pinned" 2>/dev/null)" = "example/java:25-base@$old" ] || fail "another name lifts nothing"
printf 'image example/java:25-base %s someday\n' "$young" > "$release_age_overrides_file"
if ( WORKSPACE_SKIP_RELEASE_AGE_FOR=example/java adoptable_image_reference example/java 25-base "$pinned" >/dev/null 2>&1 ); then fail "a malformed override fails with the name too"; fi
rm "$release_age_overrides_file"

# With no JVM minimum release age, the newest digest is pinned, whatever its age, with nothing held back.
records "$old" "$(( now - 10 * day ))" "$young" "$(( now - 2 * day ))"
[ "$(WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=0 adoptable_image_reference example/java 25-base "$pinned" 2>/dev/null)" = "example/java:25-base@$current" ] || fail "no JVM minimum age pins the newest digest"
case "$(WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=0 adoptable_image_reference example/java 25-base "$pinned" 2>&1 >/dev/null)" in *"Holding back"*|*"Allowing"*) fail "no JVM minimum age holds nothing back" ;; esac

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
source <(sed -n '/^property_value()/,/^}/p; /^set_property_value()/,/^}/p; /^clear_workspace_events()/,/^}/p; /^reset_base_image_state()/,/^}/p; /^prepare_base_image_policy()/,/^}/p; /^jdk_candidate_image_tag_hold()/,/^}/p; /^jdk_candidate_image_hold()/,/^}/p' "$scripts/workspace.sh")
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
[ "$hold" = "service has no example/java:27-base digest it may pin yet (JVM minimum release age 7d, or an override in $release_age_overrides_file); to take it now, add --skip-release-age-for=example/java" ] \
    || fail "a candidate tag held for its digests' age says how to take it now: '$hold'"
[ -z "$(WORKSPACE_SKIP_RELEASE_AGE_FOR=example/java jdk_candidate_image_hold service 27)" ] || fail "the name lets the candidate's young digest be pinned"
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
[ "$(jdk_candidate_image_tag_hold service 26)" = "Docker Hub has no example/java:26-base image for service" ] || fail "a major with no tag is named before its age is checked"
[ -z "$(jdk_candidate_image_tag_hold service 27)" ] || fail "a major with a tag passes the tag check"
base_image_updates_supported() { base_image_update_skip_reason="Docker is not installed"; return 1; }
[ "$(jdk_candidate_image_tag_hold service 27)" = "service's Java image can't be checked: Docker is not installed" ] || fail "an image that can't be checked holds the move, whatever the age"
base_image_updates_supported() { return 0; }
printf 'jdk 27 jdk-27.0.1.1+4 2999-01-01 a JDK override sits beside the image ones\n' > "$release_age_overrides_file"
[ "$(cd service && adoptable_image_reference example/java 27-base "$pinned" 2>/dev/null)" = "example/java:27-base@$old" ] || fail "a jdk override line doesn't break the image overrides"
rm "$release_age_overrides_file"

echo "base image digest selection: all checks passed"
