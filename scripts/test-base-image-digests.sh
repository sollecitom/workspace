#!/usr/bin/env bash
# Checks how the workspace update picks a Java base image digest, with the registry calls stubbed.
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
cd "$sandbox"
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

echo "base image digest selection: all checks passed"
