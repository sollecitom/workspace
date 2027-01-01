#!/usr/bin/env bash
set -euo pipefail

command_name="${1:?missing command}"
modules="${2:-}"
start_dir="$(pwd)"
summary_file=""
pipeline_update_summary_file=""
pipeline_internal_update_summary_file=""
pipeline_build_summary_file=""
# Every release an update step let in before its minimum release age by --skip-release-age-for in this run, as "repo<TAB>line": it outlives a failed JDK move's
# rerun, whose update finds the release already current and lets nothing in, so the repo's summary keeps the line and the name isn't reported as unused.
pipeline_release_age_allowed_file=""
# Where the Gradle problems reports written during this run are kept, for the warnings summary (see build-warnings.sh).
pipeline_problems_reports_dir=""
module_tests_run_now=""
workspace_events_file=""
last_recipe_log_file=""
license_audit_runner_ready=0
base_image_properties=""
base_image_repository=""
base_image_variant=""
base_image_current_param=""
base_image_candidate_param=""
base_image_pin_was_present=0
base_image_update_skip_reason=""
# A base image digest is pinned only once Docker Hub has carried it for the run's JVM minimum release age (none unless --jvm-minimum-release-age sets one; see
# release-age.sh), unless an override or the run's --skip-release-age-for=<the image's repository> allows it.
# Per service repo: every base image digest seen for each tag, with when Docker Hub first carried it.
readonly base_image_digests_file_name="base-image-digests.txt"
# Digests that may be pinned before the minimum release age, each until a date (format in the file).
readonly release_age_overrides_file="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/policy/release-age-overrides.txt"
workspace_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$workspace_root/scripts/jdk-version.sh"
source "$workspace_root/scripts/jdk-installs.sh"
source "$workspace_root/scripts/jdk-move.sh"
# The JDK version an update is moving every listed repo to, while the move is in flight; empty otherwise (see jdk-move.sh).
jdk_candidate=""
# The JDK version the listed repos named when the run started.
jdk_current=""
# The JDK moves and builds held back in this run, and the JDK builds let in before their minimum release age, for the update summary.
jdk_held_lines=""
jdk_allowed_lines=""
# The repo whose update or build failed on the candidate, and which step, which puts every repo back and runs the module loop again.
jdk_candidate_failed_in=""
jdk_candidate_failed_step=""
# Whether a producer was published on the candidate in this run, so an exit before the move commits says to republish.
jdk_published_on_candidate=0
# Held for the length of an update run, so a second one refuses instead of putting back the first one's move in flight.
update_lock="$workspace_root/.workspace-run-state/update.lock"

cleanup() {
    cd "$start_dir"
    rm -f "$summary_file" "$pipeline_update_summary_file" "$pipeline_internal_update_summary_file" "$pipeline_build_summary_file" "${pipeline_build_summary_file:+$pipeline_build_summary_file.totals}" "$pipeline_release_age_allowed_file"
    if [ -n "$pipeline_problems_reports_dir" ]; then
        rm -rf "$pipeline_problems_reports_dir"
    fi
    if [ -n "$workspace_events_file" ]; then
        rm -f "$workspace_events_file"
    fi
    if [ -n "$last_recipe_log_file" ]; then
        rm -f "$last_recipe_log_file"
    fi
}

on_exit() {
    local exit_code="$?"
    if [ "$exit_code" -ne 0 ]; then restore_base_image_files; fi
    if [ "$exit_code" -ne 0 ] && [ -n "$jdk_candidate" ]; then
        echo "Putting back what the move to JDK $jdk_candidate wrote, so every repo stays on JDK $jdk_current. To stop the next update retrying it until a date, add \`jdk $jdk_candidate YYYY-MM-DD reason\` to policy/version-holds.txt." >&2
        restore_jdk_move_entries
    fi
    if [ "$exit_code" -ne 0 ] && [ "$jdk_published_on_candidate" -eq 1 ]; then
        echo "This run published producers built on the JDK it was moving to, and Maven Local still holds them: run \`just build-workspace\` to publish them again on JDK $jdk_current." >&2
    fi
    drop_lock "$update_lock"
    cleanup
    exit "$exit_code"
}

trap on_exit EXIT

cd_module() {
    local module="$1"
    if [ "$module" = "workspace" ]; then
        cd "$start_dir"
    else
        cd "$start_dir/$module"
    fi
}

print_header() {
    local action="$1"
    local module="$2"
    echo ""
    echo "========================================"
    echo "$action $module..."
    echo "========================================"
}

sanitize_gradle_output() {
    perl -pe '
        s/\e\][^\a]*?(?:\a|\e\\)//g;
        s/\e\[[0-?]*[ -\/]*[@-~]//g;
    ' | tr -d '\000-\010\013-\037\177'
}

clear_workspace_events() {
    if [ -n "$workspace_events_file" ]; then
        rm -f "$workspace_events_file"
    fi
}

append_workspace_event() {
    printf '%s\n' "$1" >> "$workspace_events_file"
}

# A release the update held back, or let in before its minimum release age, shown as it happens and listed in the update summary.
report_held_release() {
    echo "$1" >&2
    if [ -n "$workspace_events_file" ]; then
        append_workspace_event "$1"
    fi
}

# The release-age lines in a recipe's output, in the order they were reported, whatever indentation and colour its step printed: each release held back, which
# every update step reports in a line starting with "Holding back", and each let in before its minimum release age by --skip-release-age-for.
release_age_lines() {
    sanitize_gradle_output | sed -nE 's/^[[:space:]]*(Holding back .*|Allowing .* before its minimum release age: --skip-release-age-for=[^[:space:]]+)[[:space:]]*$/\1/p'
}

release_age_lines_of_last_recipe() {
    [ -n "$last_recipe_log_file" ] && [ -f "$last_recipe_log_file" ] || return 0
    release_age_lines < "$last_recipe_log_file"
}

# A repo's update summary lines, each once, with the releases let in before their minimum release age last. Once by text is once by release: every step
# prints a release's line the same way each time (the time left is worked out only as the summary prints), and the lines letting a release in early that were
# kept from a failed JDK move's first pass come back beside the rerun's own.
arrange_update_summary_lines() {
    awk '
        /^[[:space:]]*$/ { next }
        seen[$0]++ { next }
        /^Allowing / { allowed[++allowed_count] = $0; next }
        { print }
        END { for (i = 1; i <= allowed_count; i++) print allowed[i] }
    '
}

# The lines letting a release in early that the given repo's update steps reported earlier in this run (pipeline_release_age_allowed_file).
release_age_allowed_lines_kept_for() {
    [ -n "$pipeline_release_age_allowed_file" ] && [ -f "$pipeline_release_age_allowed_file" ] || return 0
    awk -F '\t' -v repo="$1" '$1 == repo { sub(/^[^\t]*\t/, ""); print }' "$pipeline_release_age_allowed_file"
}

# Prints the summary lines given, keeping each one letting a release in early for the rest of the run (pipeline_release_age_allowed_file).
keep_release_age_allowed_lines() {
    local repo="$1" line

    while IFS= read -r line; do
        printf '%s\n' "$line"
        case "$line" in
            "Allowing "*) [ -z "$pipeline_release_age_allowed_file" ] || printf '%s\t%s\n' "$repo" "$line" >> "$pipeline_release_age_allowed_file" ;;
        esac
    done
}

reset_base_image_state() {
    base_image_properties=""
    base_image_repository=""
    base_image_variant=""
    base_image_current_param=""
    base_image_candidate_param=""
    base_image_pin_was_present=0
    base_image_update_skip_reason=""
}

# Runs a mode of ensure-workspace-requirements.sh on the module list. Each JDK build its install held back or let in early is kept for the update summary.
ensure_workspace_requirements() {
    local mode="$1"
    shift
    keeping_jdk_summary_lines bash "$start_dir/scripts/ensure-workspace-requirements.sh" "$mode" "$modules" "$@"
}

# Runs a command, in this shell, keeping for the update summary each line about a JDK build it reports through WORKSPACE_JDK_SUMMARY_LINES_FILE
# (report_jdk_summary_line): a line holding one back with the JDK holds, one letting one in early with the JDK builds let in. Returns the command's status.
keeping_jdk_summary_lines() {
    local lines_file line status

    lines_file=$(mktemp "${TMPDIR:-/tmp}/workspace-jdk-summary-lines.XXXXXX")
    WORKSPACE_JDK_SUMMARY_LINES_FILE="$lines_file" "$@" && status=0 || status=$?
    while IFS= read -r line; do
        case "$line" in
            "Allowing "*) jdk_allowed_lines+="${jdk_allowed_lines:+$'\n'}$line" ;;
            *) keep_jdk_held_line "$line" ;;
        esac
    done < "$lines_file"
    rm -f "$lines_file"
    return "$status"
}

base_image_updates_supported() {
    if ! command -v curl >/dev/null 2>&1; then
        base_image_update_skip_reason="curl is not installed"
        return 1
    fi

    if ! command -v jq >/dev/null 2>&1; then
        base_image_update_skip_reason="jq is not installed"
        return 1
    fi

    if ! command -v docker >/dev/null 2>&1; then
        base_image_update_skip_reason="Docker is not installed"
        return 1
    fi

    if ! docker info >/dev/null 2>&1; then
        base_image_update_skip_reason="Docker daemon is not available"
        return 1
    fi

    if ! docker buildx version >/dev/null 2>&1; then
        base_image_update_skip_reason="docker buildx is not available"
        return 1
    fi

    return 0
}

run_command_with_live_logging() {
    local command="$1"
    local log_file="$2"
    local exit_code

    set +e
    if command -v script >/dev/null 2>&1; then
        if script -q /dev/null /bin/bash -lc "$command" 2>&1 | tee "$log_file"; then
            exit_code=0
        else
            exit_code=$?
        fi
    else
        if /bin/bash -lc "$command" 2>&1 | tee "$log_file"; then
            exit_code=0
        else
            exit_code=$?
        fi
    fi
    set -e

    return "$exit_code"
}

# The environment that runs the current repo's recipe on its verified JDK, as `env VARIABLE=value … ` for a shell command; nothing for a repo without a daemon
# file (the workspace itself). The recipe runs in a login shell, which may set JAVA_HOME again, so the environment goes on its command.
recipe_jdk_environment() {
    local variables variable words="env "

    [ -f "$daemon_jvm_properties_path" ] || return 0
    variables=$(workspace_jdk_environment "$PWD") || return 1
    while IFS= read -r variable; do
        words+="$(printf '%q' "$variable") "
    done <<< "$variables"
    printf '%s' "$words"
}

# The release-age variables this run set (release-age.sh) on the recipe's command, as `env VARIABLE=value … `: the recipe runs in a login shell, whose profile
# could set them again, so they go on its command, as the JDK environment does.
recipe_release_age_environment() {
    printf 'env %q %q %q ' "WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS=${WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS:-}" \
        "WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=${WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS:-}" "WORKSPACE_SKIP_RELEASE_AGE_FOR=${WORKSPACE_SKIP_RELEASE_AGE_FOR:-}"
}

run_just_recipe_with_gradle_lock_retry() {
    local recipe="$1"
    local log_file
    local exit_code
    local shell_command
    local environment

    if [ -n "$last_recipe_log_file" ]; then
        rm -f "$last_recipe_log_file"
        last_recipe_log_file=""
    fi

    log_file=$(mktemp)
    last_recipe_log_file="$log_file"
    environment=$(recipe_jdk_environment) || exit 1
    environment+=$(recipe_release_age_environment)
    printf -v shell_command 'cd %q && %sjust --justfile ./justfile %q' "$(pwd)" "$environment" "$recipe"

    build_warnings start
    run_command_with_live_logging "$shell_command" "$log_file" && exit_code=0 || exit_code=$?
    build_warnings keep

    if [ "$exit_code" -ne 0 ] && grep -q 'Timeout waiting to lock journal cache' "$log_file"; then
        echo "Gradle cache lock detected while running '$recipe'; waiting five seconds and retrying once..."
        sleep 5
        : > "$log_file"
        run_command_with_live_logging "$shell_command" "$log_file" && exit_code=0 || exit_code=$?
        build_warnings keep
    fi

    return "$exit_code"
}

property_value() {
    local file="$1"
    local key="$2"
    awk -F= -v key="$key" '$1 == key { sub(/^[^=]*=/, "", $0); print $0; exit }' "$file"
}

set_property_value() {
    local file="$1"
    local key="$2"
    local value="$3"
    local tmp_file
    tmp_file=$(mktemp)

    awk -v key="$key" -v value="$value" '
        BEGIN { replaced = 0 }
        index($0, key "=") == 1 {
            print key "=" value
            replaced = 1
            next
        }
        { print }
        END {
            if (!replaced) {
                print key "=" value
            }
        }
    ' "$file" > "$tmp_file"

    mv "$tmp_file" "$file"
}

docker_hub_repository_path() {
    local repository="$1"
    if [[ "$repository" == */* ]]; then
        printf '%s\n' "$repository"
    else
        printf 'library/%s\n' "$repository"
    fi
}

fetch_matching_tags() {
    local repository="$1"
    local variant="$2"
    local repo_path
    local token

    repo_path=$(docker_hub_repository_path "$repository")
    token=$(curl -fsSL "https://auth.docker.io/token?service=registry.docker.io&scope=repository:${repo_path}:pull" | jq -r '.token')
    curl -fsSL -H "Authorization: Bearer ${token}" "https://registry-1.docker.io/v2/${repo_path}/tags/list?n=100000" \
        | jq -r --arg variant "$variant" '.tags[] | select(test("^[0-9]+-" + ($variant | gsub("\\."; "\\\\.")) + "$"))'
}

resolve_tag_for_major() {
    local repository="$1"
    local variant="$2"
    local major="$3"

    fetch_matching_tags "$repository" "$variant" | awk -v expected="${major}-${variant}" '$0 == expected { print; exit }'
}

resolve_image_digest() {
    local image="$1"

    docker buildx imagetools inspect "$image" --format '{{.Manifest.Digest}}'
}

resolve_image_reference() {
    local repository="$1"
    local tag="$2"
    local digest

    digest=$(resolve_image_digest "${repository}:${tag}")
    if [ -z "$digest" ]; then
        echo "Failed to resolve the image index digest for ${repository}:${tag}" >&2
        exit 1
    fi

    printf '%s:%s@%s\n' "$repository" "$tag" "$digest"
}

# A time as ISO 8601 in UTC, the same with GNU and BSD tools.
iso_time() {
    jq -rn --argjson seconds "$1" '$seconds | todate'
}

# When Docker Hub pushed the tag's current digest (epoch seconds), if that digest is the given one; nothing otherwise.
docker_hub_push_epoch_seconds() {
    local repository="$1"
    local tag="$2"
    local digest="$3"
    local tag_json

    tag_json=$(curl -fsSL "https://hub.docker.com/v2/repositories/$(docker_hub_repository_path "$repository")/tags/${tag}" 2>/dev/null) || return 0
    printf '%s\n' "$tag_json" \
        | jq -r --arg digest "$digest" 'try (select(.digest == $digest) | .tag_last_pushed | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 | floor | tostring) catch empty' 2>/dev/null || true
}

# Each digest recorded for a tag in a repo's base image digests file, as "digest first-carried-epoch-seconds".
# Fails on a malformed line, so a damaged record never decides what is pinned.
recorded_base_image_digests() {
    local file="$1"
    local tag="$2"
    local line_tag digest first_carried rest

    [ -f "$file" ] || return 0
    while read -r line_tag digest first_carried rest; do
        case "$line_tag" in ''|'#'*) continue ;; esac
        if ! [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ && "$first_carried" =~ ^[0-9]+$ ]]; then
            echo "Malformed line in $file: $line_tag $digest $first_carried $rest" >&2
            return 1
        fi
        if [ "$line_tag" = "$tag" ]; then
            printf '%s %s\n' "$digest" "$first_carried"
        fi
    done < "$file"
}

record_base_image_digest() {
    local file="$1"
    local tag="$2"
    local digest="$3"
    local first_carried="$4"

    if [ ! -f "$file" ]; then
        printf '%s\n' "# Every base image digest seen for each tag, with when Docker Hub first carried it (epoch seconds, then UTC)." \
            "# Written by the workspace update; the newest digest carried for the minimum release age is the one pinned." > "$file"
    fi
    printf '%s %s %s %s\n' "$tag" "$digest" "$first_carried" "$(iso_time "$first_carried")" >> "$file"
}

# The reason of an unexpired override letting a digest be pinned before the minimum release age; nothing when none applies.
# An expired override is reported and ignored; a malformed line fails, so a damaged override never pins anything.
active_release_age_override() {
    local image="$1"
    local digest="$2"
    local today
    local kind line_image line_digest until reason

    [ -f "$release_age_overrides_file" ] || return 0
    today=$(date -u +%F)
    while read -r kind line_image line_digest until reason; do
        case "$kind" in ''|'#'*|jdk) continue ;; esac
        if ! [[ "$kind" = image && "$line_digest" =~ ^sha256:[0-9a-f]{64}$ && "$until" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && -n "$reason" ]]; then
            echo "Malformed line in $release_age_overrides_file: $kind $line_image $line_digest $until $reason" >&2
            return 1
        fi
        [ "$line_image" = "$image" ] && [ "$line_digest" = "$digest" ] || continue
        if [[ "$today" > "$until" ]]; then
            echo "Release age override for ${image}@${digest} expired on ${until}; remove it from $release_age_overrides_file" >&2
        else
            printf '%s\n' "$reason"
        fi
    done < "$release_age_overrides_file"
}

# The reference to pin for a tag: the newest digest Docker Hub first carried at least the JVM minimum release age ago, or one
# an unexpired override or the run's --skip-release-age-for=<repository> allows; otherwise the reference already pinned. The
# tag's current digest is recorded on first sight, with Docker Hub's push time when it reports one for that digest, or now.
# Reports each digest held back, saying how to take it now, and each the name lets in.
adoptable_image_reference() {
    local repository="$1"
    local tag="$2"
    local pinned="$3"
    local state_file="$PWD/$base_image_digests_file_name"
    local reference digest pushed now adoptable_until recorded minimum
    local candidate first_carried override by_name chosen="" chosen_first_carried=-1 chosen_by_name=0 pinned_first_carried

    reference=$(resolve_image_reference "$repository" "$tag") || exit 1
    digest="${reference##*@}"
    now=$(date -u +%s)
    recorded=$(recorded_base_image_digests "$state_file" "$tag") || exit 1
    if ! printf '%s\n' "$recorded" | awk -v digest="$digest" '$1 == digest { found = 1 } END { exit !found }'; then
        pushed=$(docker_hub_push_epoch_seconds "$repository" "$tag" "$digest")
        if ! [[ "$pushed" =~ ^[0-9]+$ ]]; then
            pushed="$now"
        fi
        record_base_image_digest "$state_file" "$tag" "$digest" "$pushed"
        recorded=$(recorded_base_image_digests "$state_file" "$tag") || exit 1
    fi

    minimum=$(release_age_jvm_minimum_seconds) || exit 1
    adoptable_until=$(( now - minimum ))
    while read -r candidate first_carried; do
        [ -n "$candidate" ] || continue
        override=$(active_release_age_override "${repository}:${tag}" "$candidate") || exit 1
        # Adoption is the one explicit branch: a digest is a candidate only when old enough, overridden, or named to take now.
        by_name=0
        if [ "$first_carried" -le "$adoptable_until" ]; then
            :
        elif [ -n "$override" ]; then
            echo "Allowing Java image ${repository}:${tag}@${candidate} before its minimum release age: ${override}" >&2
        elif release_age_skipped_for "$repository"; then
            by_name=1
        else
            report_held_release "Holding back Java image ${repository}:${tag}@${candidate} $(release_age_held_clause "first carried" "$first_carried" "$minimum" "$repository")"
            continue
        fi
        if [ "$first_carried" -gt "$chosen_first_carried" ]; then
            chosen="$candidate"
            chosen_first_carried="$first_carried"
            chosen_by_name="$by_name"
        fi
    done <<< "$recorded"

    # Never move back: a digest Docker Hub first carried before the pinned one (an urgent fix pinned by an override that
    # has since expired, say) is not chosen over it.
    if [ "$pinned" = "${repository}:${tag}@${pinned##*@}" ]; then
        pinned_first_carried=$(printf '%s\n' "$recorded" | awk -v digest="${pinned##*@}" '$1 == digest { print $2; exit }')
        if [[ "$pinned_first_carried" =~ ^[0-9]+$ ]] && [ -n "$chosen" ] && [ "$chosen_first_carried" -lt "$pinned_first_carried" ]; then
            echo "Keeping Java image ${pinned}: ${repository}:${tag}@${chosen} was first carried before it" >&2
            chosen=""
        fi
    fi

    if [ -n "$chosen" ]; then
        # Reported only for a digest the name lets in that changes the pin.
        [ "$chosen_by_name" -eq 0 ] || [ "${repository}:${tag}@${chosen}" = "$pinned" ] || report_held_release "$(release_age_allowing_line "Java image ${repository}:${tag}@${chosen}" "$repository")"
        printf '%s:%s@%s\n' "$repository" "$tag" "$chosen"
    else
        printf '%s\n' "$pinned"
    fi
}

# Pins the newest digest of the repo's Java image tag it may pin: the tag is <JDK version>-<variant>, so the image's major is always the repo's JDK version.
prepare_base_image_policy() {
    local module="$1"
    local jdk_version
    local target_tag

    reset_base_image_state
    workspace_events_file="$(pwd)/.update-workspace-events"
    clear_workspace_events

    [ -f gradle.properties ] || return 0

    if grep -q '^dockerBaseImageMajor=' gradle.properties; then
        echo "dockerBaseImageMajor in $(pwd)/gradle.properties is removed: the image follows the JDK version in $daemon_jvm_properties_path" >&2
        exit 1
    fi
    base_image_repository=$(property_value gradle.properties dockerBaseImageRepository)
    base_image_variant=$(property_value gradle.properties dockerBaseImageVariant)

    if [ -z "$base_image_repository" ] || [ -z "$base_image_variant" ]; then
        return 0
    fi

    if ! base_image_updates_supported; then
        append_workspace_event "Java image update skipped: ${base_image_update_skip_reason}."
        return 0
    fi

    base_image_current_param=$(property_value gradle.properties dockerBaseImageParam)
    if grep -q '^dockerBaseImageParam=' gradle.properties; then base_image_pin_was_present=1; fi
    jdk_version=$(daemon_jdk_version "$PWD") || exit 1

    target_tag=$(resolve_tag_for_major "$base_image_repository" "$base_image_variant" "$jdk_version")
    if [ -z "$target_tag" ]; then
        echo "Failed to resolve ${base_image_repository}:${jdk_version}-${base_image_variant}" >&2
        exit 1
    fi

    base_image_candidate_param=$(adoptable_image_reference "$base_image_repository" "$target_tag" "$base_image_current_param") || exit 1
    base_image_properties="$PWD/gradle.properties"
    if [ -n "$base_image_candidate_param" ] && [ "$base_image_candidate_param" != "$base_image_current_param" ]; then
        if [ -n "$jdk_candidate" ]; then
            back_up_property_before_write "$module" gradle.properties dockerBaseImageParam "$base_image_candidate_param"
        fi
        set_property_value "$base_image_properties" dockerBaseImageParam "$base_image_candidate_param"
    fi
}

# Why a service can't move to the given JDK major, whatever the minimum release age, or nothing when it can (or isn't a service): its Java image must be
# checkable and have a tag <major>-<variant>.
jdk_candidate_image_tag_hold() {
    local repo="$1"
    local major="$2"
    local properties="$start_dir/$repo/gradle.properties"
    local repository variant

    [ -f "$properties" ] || return 0
    repository=$(property_value "$properties" dockerBaseImageRepository)
    variant=$(property_value "$properties" dockerBaseImageVariant)
    [ -n "$repository" ] && [ -n "$variant" ] || return 0
    if ! base_image_updates_supported; then
        printf "%s's Java image can't be checked: %s\n" "$repo" "$base_image_update_skip_reason"
        return 0
    fi
    if [ -z "$(resolve_tag_for_major "$repository" "$variant" "$major")" ]; then
        printf 'Docker Hub has no %s:%s-%s image for %s\n' "$repository" "$major" "$variant" "$repo"
    fi
}

# Why a service can't move to the given JDK major yet, or nothing when it can (or isn't a service): it needs a digest of <major>-<variant> it may pin. The
# function that picks the pin falls back to the reference already pinned when none qualifies, which counts as no digest here. Checking records the tag's
# digests, so their minimum release age starts counting before the move. Asked once jdk_candidate_image_tag_hold found the tag, <major>-<variant>. Held for
# the digests' age, it says when the first of them becomes adoptable, and ends with the flag that takes one now.
jdk_candidate_image_hold() {
    local repo="$1"
    local major="$2"
    local properties="$start_dir/$repo/gradle.properties"
    local repository variant tag pinned reference minimum first_young

    [ -f "$properties" ] || return 0
    repository=$(property_value "$properties" dockerBaseImageRepository)
    variant=$(property_value "$properties" dockerBaseImageVariant)
    [ -n "$repository" ] && [ -n "$variant" ] || return 0
    tag="${major}-${variant}"
    pinned=$(property_value "$properties" dockerBaseImageParam)
    if ! reference=$(cd "$start_dir/$repo" && adoptable_image_reference "$repository" "$tag" "$pinned" 2>/dev/null); then
        printf "%s's %s:%s digests can't be read\n" "$repo" "$repository" "$tag"
    elif [ "${reference%@*}" != "$repository:$tag" ]; then
        minimum=$(release_age_jvm_minimum_seconds) || return 1
        first_young=$(recorded_base_image_digests "$start_dir/$repo/$base_image_digests_file_name" "$tag" \
            | awk -v young_after="$(( $(date -u +%s) - minimum ))" '$2 > young_after && (first == "" || $2 < first) { first = $2 } END { print first }')
        if [ -n "$first_young" ]; then
            printf '%s has no %s:%s digest it may pin %s\n' "$repo" "$repository" "$tag" "$(release_age_held_clause "first carried" "$first_young" "$minimum" "$repository")"
        else
            printf '%s has no %s:%s digest it may pin yet; %s\n' "$repo" "$repository" "$tag" "$(release_age_hint "$repository")"
        fi
    fi
}

restore_base_image_files() {
    [ -n "$base_image_properties" ] || return 0
    local pin
    pin=$(property_value "$base_image_properties" dockerBaseImageParam)
    if [ "$pin" = "$base_image_candidate_param" ] && [ "$pin" != "$base_image_current_param" ]; then
        if [ "$base_image_pin_was_present" -eq 1 ]; then
            set_property_value "$base_image_properties" dockerBaseImageParam "$base_image_current_param"
        else
            sed -i '' '/^dockerBaseImageParam=/d' "$base_image_properties"
        fi
    fi
    base_image_properties=""
}

remove_stale_accepted_vulnerabilities() {
    local module="$1"
    local ignore_file=".trivyignore"
    local stale_files=()
    local stale_file
    local id
    local messages=()
    local accepted_count

    [ -f "$ignore_file" ] || return 0
    local scan_project scan_projects
    [ -n "${WORKSPACE_SCAN_RUN:-}" ] || return 0
    # Each scan project must supply evidence from this update. Ignore orphaned build directories.
    scan_projects=$(find . \( -name .gradle -o -name .git -o -name build \) -prune -o -path '*/security-scan/build.gradle.kts' -print) || return 1
    [ -n "$scan_projects" ] || return 0
    while IFS= read -r scan_project; do
        stale_file="${scan_project%/*}/build/security-scan/stale-accepted-vulnerabilities.txt"
        if [ ! -f "$stale_file" ] || [ ! -f "$stale_file.run" ] || [ "$(cat "$stale_file.run")" != "$WORKSPACE_SCAN_RUN" ]; then
            echo "Skipping exception cleanup for $module. Missing current scan for $scan_project." >&2
            return 0
        fi
        stale_files+=("$stale_file")
    done <<< "$scan_projects"
    [ "${#stale_files[@]}" -gt 0 ] || return 0

    cp "$ignore_file" "${ignore_file}.updated"
    for id in $(for stale_file in "${stale_files[@]}"; do sort -u "$stale_file"; done | sort | uniq -c | awk -v scans="${#stale_files[@]}" '$1 == scans { print $2 }'); do
        awk -v id="$id" '{ entry = $0; sub(/#.*/, "", entry); gsub(/[[:space:]]/, "", entry); if (entry != id) print }' "${ignore_file}.updated" > "${ignore_file}.tmp"
        mv "${ignore_file}.tmp" "${ignore_file}.updated"
        messages+=("Accepted vulnerability ${id} removed from .trivyignore: no image reports it any more.")
    done
    if cmp -s "$ignore_file" "${ignore_file}.updated"; then
        rm -f "${ignore_file}.updated"
    else
        if [ -n "$jdk_candidate" ]; then back_up_file_before_write "$module" "$ignore_file" "${ignore_file}.updated"; fi
        mv "${ignore_file}.updated" "$ignore_file"
    fi
    if [ "${#messages[@]}" -eq 0 ]; then
        accepted_count=$(awk '{ sub(/#.*/, ""); if ($0 ~ /[^[:space:]]/) count++ } END { print count + 0 }' "$ignore_file")
        messages+=(".trivyignore: no stale entries (${accepted_count} accepted).")
    fi

    printf '%s\n' "${messages[@]}"
    [ -n "$pipeline_update_summary_file" ] || return 0
    if [ "$(tail -n 1 "$pipeline_update_summary_file")" = "${module}: No dependencies were updated." ]; then
        sed -i '' '$d' "$pipeline_update_summary_file"
        echo "$module" >> "$pipeline_update_summary_file"
    fi
    printf '  %s\n' "${messages[@]}" >> "$pipeline_update_summary_file"
}

# The update summary of the current repo after its update step: what the update changed (collect_module_summary) and the releases the step held back or let in
# before their minimum release age, read from its output, so they reach the summary whatever the repo's own updateSummary task prints; for the workspace
# itself, the JDK holds and the JDK builds let in early too.
module_update_summary() {
    local module="$1"

    {
        [ "$module" != workspace ] || printf '%s\n' "$jdk_held_lines"
        collect_module_summary
        release_age_lines_of_last_recipe
        [ "$module" != workspace ] || printf '%s\n' "$jdk_allowed_lines"
        release_age_allowed_lines_kept_for "$module"
    } | arrange_update_summary_lines | keep_release_age_allowed_lines "$module"
}

# The repo's update summary. A repo whose verified JDK can't be found fails the run, reported, as a recipe would, rather than showing an empty summary.
collect_module_summary() {
    if [ -x ./gradlew ]; then
        if ! workspace_jdk_environment "$PWD" >/dev/null; then
            echo "Couldn't collect the update summary of $module on its JDK version (see above)" >&2
            exit 1
        fi
        WORKSPACE_UPDATE_EVENTS_FILE="$workspace_events_file" with_workspace_jdk "$PWD" ./gradlew -q updateSummary 2>/dev/null \
            | sanitize_gradle_output \
            | grep -Ev '^(retries|retryBackOffMs): ' || true
    fi
}

build_test_counts() {
    local sanitized_log_file

    [ -n "$last_recipe_log_file" ] || return 0
    [ -f "$last_recipe_log_file" ] || return 0

    sanitized_log_file=$(mktemp)
    sanitize_gradle_output < "$last_recipe_log_file" > "$sanitized_log_file"
    awk '
        /Aggregated Test Metrics:/ { aggregated = 1; in_block = 1; next }
        in_block && /Total Tests Run:/ { run += $NF; next }
        in_block && /Total Tests Passed:/ { passed += $NF; next }
        in_block && /Total Tests Failed:/ { failed += $NF; next }
        in_block && /Total Tests Skipped:/ { skipped += $NF; in_block = 0; next }
        /^[[:space:]]*>[[:space:]]+Tests:/ { task_run += $NF }
        /^[[:space:]]*>[[:space:]]+Passed:/ { task_passed += $NF }
        /^[[:space:]]*>[[:space:]]+Failed:/ { task_failed += $NF }
        /^[[:space:]]*>[[:space:]]+Skipped:/ { task_skipped += $NF }
        END {
            if (aggregated) {
                printf "%s %s %s %s\n", run + 0, passed + 0, failed + 0, skipped + 0
            } else if (task_run > 0) {
                printf "%s %s %s %s\n", task_run + 0, task_passed + 0, task_failed + 0, task_skipped + 0
            }
        }
    ' "$sanitized_log_file"
    rm -f "$sanitized_log_file"
}

format_duration() {
    local seconds="$1"

    if [ "$seconds" -ge 60 ]; then
        printf '%dm %02ds' $((seconds / 60)) $((seconds % 60))
    else
        printf '%ds' "$seconds"
    fi
}

print_build_test_summary() {
    local module="$1"
    local counts
    local tests
    local passed
    local failed
    local skipped

    counts="$(build_test_counts)"
    if [ -n "$counts" ]; then
        read -r tests passed failed skipped <<< "$counts"
        echo "Tests for $module: ${tests} run, ${passed} passed, ${failed} failed, ${skipped} skipped."
        module_tests_run_now="$tests"
    else
        echo "Tests for $module: no tests ran (none, or all up to date)."
        module_tests_run_now=0
    fi
}

recorded_test_counts() {
    find build/test-results -name 'TEST-*.xml' -print0 2>/dev/null \
        | xargs -0 grep -ho '<testsuite [^>]*' 2>/dev/null \
        | perl -ne '($t) = /\btests="(\d+)"/; ($s) = /\bskipped="(\d+)"/; $total += $t; $skipped += $s; END { printf "%d %d\n", $total, $skipped }'
}

record_module_build_summary() {
    local module="$1"
    local duration_seconds="$2"
    local total
    local skipped
    local run_now="${module_tests_run_now:-0}"
    local up_to_date
    local tests_description

    cd_module "$module"
    read -r total skipped <<< "$(recorded_test_counts)"
    total="${total:-0}"
    skipped="${skipped:-0}"
    [ "$run_now" -le "$total" ] || total="$run_now"
    up_to_date=$((total - run_now))
    if [ "$total" -eq 0 ]; then
        tests_description="no tests"
    else
        tests_description="${total} tests: ${run_now} run now, ${up_to_date} up to date, ${skipped} skipped"
    fi
    printf '%-26s %8s   %s\n' "$module" "$(format_duration "$duration_seconds")" "$tests_description" >> "$pipeline_build_summary_file"
    printf '%s %s %s\n' "$total" "$run_now" "$skipped" >> "${pipeline_build_summary_file}.totals"
}

print_build_summary() {
    local setup_seconds="$1"
    local wall_seconds="$2"
    local totals

    totals="$(awk '{ total += $1; run += $2; skipped += $3 } END { if (total > 0) printf "%s tests: %s run now, %s up to date, %s skipped", total, run, total - run, skipped }' "${pipeline_build_summary_file}.totals" 2>/dev/null || true)"
    {
        printf '%-26s %8s\n' "workspace checks" "$(format_duration "$setup_seconds")"
        printf '%-26s %8s   %s\n' "Total (wall time)" "$(format_duration "$wall_seconds")" "${totals:-no tests}"
    } >> "$pipeline_build_summary_file"
    rm -f "${pipeline_build_summary_file}.totals"
    summary_file="$pipeline_build_summary_file"
    print_summary_box "BUILD SUMMARY" "No builds ran."
}

# Starts or keeps the current repo's Gradle problems report for the warnings summary; does nothing when the run has none.
build_warnings() {
    WORKSPACE_PROBLEMS_REPORTS_DIR="$pipeline_problems_reports_dir" bash "$start_dir/scripts/build-warnings.sh" "$1" || true
}

print_warning_lines() {
    sed -e 's/^/║ /' -e 's/ $//'
}

# Runs after every step has passed, so nothing here fails the run: a summary that can't be made says the warnings are unknown.
print_warnings_summary() {
    local empty_message="No warnings from the tasks this run executed (up-to-date tasks report none)."

    summary_file="$pipeline_problems_reports_dir/summary.txt"
    if ! WORKSPACE_PROBLEMS_REPORTS_DIR="$pipeline_problems_reports_dir" bash "$start_dir/scripts/build-warnings.sh" summary > "$summary_file"; then
        rm -f "$summary_file" 2>/dev/null || true
        empty_message="Could not summarise the warnings (see the error above), so this run's warnings are unknown."
    fi
    print_summary_box "WARNINGS" "$empty_message" print_warning_lines
}

commit_wip_if_needed() {
    local module="${1:-this repo}"

    if [ -z "$(git status --porcelain)" ]; then
        return 0
    fi

    echo "Creating WIP commit in ${module} to preserve local changes before pull."
    git add -A
    git commit -am "WIP"
}

append_module_summary() {
    local target_file="$1"
    local module="$2"
    local module_summary="$3"
    local empty_message="$4"

    if printf '%s\n' "$module_summary" | grep -q '[^[:space:]]'; then
        echo "$module" >> "$target_file"
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            printf '  %s\n' "$line" >> "$target_file"
        done <<< "$module_summary"
    else
        echo "$module: $empty_message" >> "$target_file"
    fi
}

print_summary_lines() {
    while IFS= read -r line; do
        if [[ "$line" != " "* ]]; then
            echo "║ ▸ $line"
        else
            echo "║  $line"
        fi
    done
}

# Group only when rendering. Image fallback and Trivy cleanup can append rows after updateSummary.
print_update_lines() {
    awk '
        function add(section, line) {
            if (last[section] != module) {
                rows[section] = rows[section] "║ ▸ " module "\n"
                last[section] = module
            }
            rows[section] = rows[section] "║  " line "\n"
        }
        function print_section(title) {
            if (rows[title] == "") return
            if (printed++) print "║"
            print "║ " title
            printf "%s", rows[title]
        }
        /^$/ { next }
        /^[^ ]/ {
            module = $0
            if (/: No dependencies were updated[.]$/)
                rows["UNCHANGED"] = rows["UNCHANGED"] "║ ▸ " module "\n"
            next
        }
        # The convention plugin prefixes catalog keys with "Dependency"; the bootstrap build does not.
        /^  (currentVersion:|(Dependency )?sollecitom[.:-])/ { add("INTERNAL PROJECTS", $0); next }
        /^  (Holding back |--skip-release-age-for=)/ { add("HELD BACK", $0); next }
        { add("OTHER UPDATES", $0) }
        END {
            print_section("INTERNAL PROJECTS")
            print_section("OTHER UPDATES")
            print_section("HELD BACK")
            print_section("UNCHANGED")
        }
    '
}

# The update summary as printed: each release held back with the time left before it becomes adoptable, worked out now.
print_update_summary() {
    local line

    while IFS= read -r line; do
        case "$line" in
            "  Holding back "*) printf '  %s\n' "$(release_age_with_time_left "${line#  }")" ;;
            *) printf '%s\n' "$line" ;;
        esac
    done | print_update_lines
}

# Adds to the update summary each name --skip-release-age-for gave that let nothing in during the run, in a group of its own under Held back, so a stale name
# in a command isn't silently ignored. What the names let in comes from the run-wide file given second (pipeline_release_age_allowed_file), which a failed JDK
# move's rerun doesn't clear.
append_unused_release_age_names() {
    local file="$1"
    local allowed_file="$2"
    local used name lines=""

    used=$(sed -nE 's/^.*Allowing .* before its minimum release age: --skip-release-age-for=([^[:space:]]+)$/\1/p' "$allowed_file")
    for name in $(printf '%s\n' "${WORKSPACE_SKIP_RELEASE_AGE_FOR:-}" | tr ',' ' '); do
        printf '%s\n' "$used" | grep -Fxq -- "$name" \
            || lines+="  --skip-release-age-for=$name changed nothing: no update step held it back for its minimum release age in this run"$'\n'
    done
    [ -z "$lines" ] || printf -- '--skip-release-age-for\n%s' "$lines" >> "$file"
}

print_summary_box() {
    local title="$1"
    local empty_message="$2"

    echo ""
    echo "╔══════════════════════════════════════════════════════════════════════════════"
    echo "║ $title"
    echo "╠══════════════════════════════════════════════════════════════════════════════"
    if [ -s "$summary_file" ]; then
        echo "║"
        "${3:-print_summary_lines}" < "$summary_file"
        echo "║"
    else
        echo "║"
        echo "║  $empty_message"
        echo "║"
    fi
    echo "╚══════════════════════════════════════════════════════════════════════════════"
    echo ""
}

just_recipe_exists() {
    local recipe="$1"
    just --justfile ./justfile --summary 2>/dev/null | tr ' ' '\n' | grep -Fxq "$recipe"
}

validate_workspace_recipes() {
    local module step recipe directory available
    for module in $modules; do
        directory="$start_dir/$module"
        [ "$module" != workspace ] || directory="$start_dir"
        [ -f "$directory/justfile" ] || { echo "Missing $directory/justfile" >&2; return 1; }
        available=$(just --justfile "$directory/justfile" --summary)
        for step in "$@"; do
            case "$step" in
                license-audit*) continue ;;
                update) recipe=update-all ;;
                update-internal) recipe=update-internal-dependencies ;;
                publish)
                    case " ${WORKSPACE_PRODUCERS:-} " in
                        *" $module "*) recipe=publish ;;
                        *) continue ;;
                    esac ;;
                *) recipe=$step ;;
            esac
            case " $available " in
                *" $recipe "*) ;;
                *) echo "Missing recipe $recipe in $directory/justfile" >&2; return 1 ;;
            esac
        done
    done
}

run_module_pull() {
    local module="$1"
    print_header "Pulling" "$module"
    cd_module "$module"
    commit_wip_if_needed "$module"
    just --justfile ./justfile pull
    echo "✓ $module pulled successfully"
}

run_module_update() {
    local module="$1"
    local keep_state="${2:-0}"

    print_header "Updating" "$module"
    cd_module "$module"
    prepare_base_image_policy "$module"
    if ! WORKSPACE_UPDATE_EVENTS_FILE="$workspace_events_file" run_just_recipe_with_gradle_lock_retry update-all; then
        fail_step "$module" "update step"
        return 0
    fi
    if [ -n "$summary_file" ]; then
        module_summary=$(module_update_summary "$module")
        append_module_summary "$summary_file" "$module" "$module_summary" "No dependencies were updated."
    fi
    if [ "$keep_state" -eq 0 ]; then
        clear_workspace_events
        reset_base_image_state
    fi
    echo "✓ $module updated successfully"
}

run_module_update_internal() {
    local module="$1"

    print_header "Updating internal dependencies for" "$module"
    cd_module "$module"
    WORKSPACE_UPDATE_EVENTS_FILE="$workspace_events_file" run_just_recipe_with_gradle_lock_retry update-internal-dependencies
    if [ -n "$summary_file" ]; then
        module_summary=$(collect_module_summary)
        append_module_summary "$summary_file" "$module" "$module_summary" "No internal dependency updates were applied."
    fi
    echo "✓ $module internal dependencies updated successfully"
}

# A failed update step or build exits, as it always has, unless a JDK move is in flight: then the run puts every repo back and goes round again without it.
fail_step() {
    local module="$1"
    local step="$2"

    [ -n "$jdk_candidate" ] || exit 1
    jdk_candidate_failed_in="$module"
    jdk_candidate_failed_step="$step"
}

run_module_build() {
    local module="$1"
    local keep_state="${2:-0}"

    print_header "Building" "$module"
    cd_module "$module"
    if ! run_just_recipe_with_gradle_lock_retry build; then
        fail_step "$module" build
        return 0
    fi
    if [ -n "$summary_file" ]; then
        module_summary=$(collect_module_summary)
        append_module_summary "$summary_file" "$module" "$module_summary" "No build-triggered dependency changes detected."
    fi
    if [ "$keep_state" -eq 0 ]; then
        clear_workspace_events
        reset_base_image_state
    fi
    base_image_properties=""
    print_build_test_summary "$module"
    echo "✓ $module built successfully"
}

run_module_rebuild() {
    local module="$1"
    local keep_state="${2:-0}"

    print_header "Rebuilding" "$module"
    cd_module "$module"
    if ! run_just_recipe_with_gradle_lock_retry rebuild; then
        fail_step "$module" build
        return 0
    fi
    if [ "$keep_state" -eq 0 ]; then
        clear_workspace_events
        reset_base_image_state
    fi
    base_image_properties=""
    print_build_test_summary "$module"
    echo "✓ $module rebuilt successfully"
}

run_module_publish() {
    local module="$1"
    print_header "Publishing" "$module"
    cd_module "$module"
    if just_recipe_exists publish; then
        run_just_recipe_with_gradle_lock_retry publish
        echo "✓ $module published successfully"
    else
        echo "Skipping publish for $module; no publish recipe."
    fi
}

run_module_push() {
    local module="$1"
    print_header "Pushing" "$module"
    cd_module "$module"
    just --justfile ./justfile push
    echo "✓ $module pushed successfully"
}

run_module_cleanup() {
    local module="$1"
    print_header "Cleaning" "$module"
    cd_module "$module"
    just --justfile ./justfile cleanup
    echo "✓ $module cleaned successfully"
}

ensure_license_audit_runner() {
    local runner_binary="$start_dir/tools/modules/license-audit/app/build/install/tools-license-audit-app/bin/tools-license-audit-app"
    # Reinstall when the binary is missing, not only when the flag is unset: a `rebuild` of the
    # `tools` module cleans the runner's own build/install directory after it was first prepared,
    # so the cached "ready" flag alone would skip reinstalling and the audit would fail.
    if [ "$license_audit_runner_ready" -eq 1 ] && [ -x "$runner_binary" ]; then
        return 0
    fi

    print_header "Preparing" "license audit runner"
    cd "$start_dir/tools"
    with_workspace_jdk "$start_dir/tools" ./gradlew --quiet --warning-mode none --no-configuration-cache :tools-license-audit-app:installDist
    license_audit_runner_ready=1
    echo "✓ License audit runner prepared successfully"
}

# The JDK the licence-audit runner runs on: the workspace's verified install of tools' JDK version, which its Gradle compiled it for. It's the one JVM the
# workspace runs outside Gradle.
license_audit_runner_java_home() {
    local jdk_version

    jdk_version=$(daemon_jdk_version "$start_dir/tools") || return 1
    workspace_jdk_home "$jdk_version"
}

run_module_license_audit() {
    local module="$1"
    local compact_mode="${2:-0}"
    local java_home

    if [ "$module" = "workspace" ]; then
        echo "Skipping license audit for workspace; no repo-level dependencies to scan."
        return 0
    fi

    ensure_license_audit_runner
    print_header "Auditing licenses for" "$module"
    cd "$start_dir/tools"
    java_home=$(license_audit_runner_java_home) || exit 1
    if [ "$compact_mode" -eq 1 ]; then
        JAVA_HOME="$java_home" ./modules/license-audit/app/build/install/tools-license-audit-app/bin/tools-license-audit-app workspace --compact "$module"
    else
        JAVA_HOME="$java_home" ./modules/license-audit/app/build/install/tools-license-audit-app/bin/tools-license-audit-app workspace "$module"
    fi
    echo "✓ $module license audit completed successfully"
}

run_step_license_audit() {
    local module
    local compact_mode="${1:-0}"

    for module in $modules; do
        run_module_license_audit "$module" "$compact_mode"
    done

    echo ""
    echo "✓ All module license audits completed successfully!"
}

execute_requires_workspace_requirements() {
    local step
    for step in "$@"; do
        case "$step" in
            pull|update|update-internal|build|publish|rebuild|license-audit|license-audit-compact)
                return 0
                ;;
        esac
    done
    return 1
}

validate_execute_steps() {
    local previous_rank=0
    local step
    local step_rank
    local seen_steps=""

    if [ "$#" -eq 0 ]; then
        echo "No pipeline steps were provided." >&2
        exit 1
    fi

    for step in "$@"; do
        case "$step" in
            pull) step_rank=10 ;;
            update|update-internal) step_rank=20 ;;
            build|rebuild) step_rank=30 ;;
            publish|push) step_rank=40 ;;
            license-audit|license-audit-compact) step_rank=45 ;;
            cleanup) step_rank=50 ;;
            *)
                echo "Unsupported workspace pipeline step: $step" >&2
                exit 1
                ;;
        esac

        case " $seen_steps " in
            *" $step "*)
                echo "Duplicate workspace pipeline step: $step" >&2
                exit 1
                ;;
        esac
        seen_steps="${seen_steps} ${step}"

        if [ "$step_rank" -lt "$previous_rank" ]; then
            echo "Invalid workspace pipeline order: '$step' cannot come after a later-stage step." >&2
            exit 1
        fi

        if { [ "$step" = "build" ] && [[ " $seen_steps " == *" rebuild "* ]]; } \
            || { [ "$step" = "rebuild" ] && [[ " $seen_steps " == *" build "* ]]; }; then
            echo "Use either 'build' or 'rebuild' in a workspace pipeline, not both." >&2
            exit 1
        fi

        previous_rank="$step_rank"
    done
}

pipeline_includes_step() {
    local expected_step="$1"
    shift
    local step

    for step in "$@"; do
        if [ "$step" = "$expected_step" ]; then
            return 0
        fi
    done

    return 1
}

run_module_pipeline() {
    local module="$1"
    shift
    local steps=("$@")
    local step
    local has_pending_base_image_state=0

    for step in "${steps[@]}"; do
        case "$step" in
            pull)
                summary_file=""
                run_module_pull "$module"
                ;;
            update)
                has_pending_base_image_state=1
                summary_file="$pipeline_update_summary_file"
                if [ -n "$jdk_candidate" ] && [ -f "$start_dir/$module/$daemon_jvm_properties_path" ] && ! move_repo_to_jdk_candidate "$module"; then
                    fail_step "$module" "move"
                    return 0
                fi
                run_module_update "$module" 1
                [ -z "$jdk_candidate_failed_in" ] || return 0
                ;;
            update-internal)
                summary_file="$pipeline_internal_update_summary_file"
                run_module_update_internal "$module"
                ;;
            build)
                summary_file=""
                if [ "$has_pending_base_image_state" -eq 1 ]; then
                    run_module_build "$module" 1
                    [ -z "$jdk_candidate_failed_in" ] || return 0
                    remove_stale_accepted_vulnerabilities "$module"
                else
                    run_module_build "$module"
                fi
                ;;
            rebuild)
                summary_file=""
                if [ "$has_pending_base_image_state" -eq 1 ]; then
                    run_module_rebuild "$module" 1
                    [ -z "$jdk_candidate_failed_in" ] || return 0
                    remove_stale_accepted_vulnerabilities "$module"
                else
                    run_module_rebuild "$module"
                fi
                ;;
            publish)
                summary_file=""
                case " ${WORKSPACE_PRODUCERS:-} " in *" $module "*) [ -z "$jdk_candidate" ] || jdk_published_on_candidate=1 ;; esac
                run_module_publish "$module"
                ;;
            push)
                summary_file=""
                run_module_push "$module"
                ;;
            license-audit)
                summary_file=""
                run_module_license_audit "$module"
                ;;
            license-audit-compact)
                summary_file=""
                run_module_license_audit "$module" 1
                ;;
            cleanup)
                summary_file=""
                if [ "$has_pending_base_image_state" -eq 1 ]; then
                    clear_workspace_events
                    reset_base_image_state
                    has_pending_base_image_state=0
                fi
                run_module_cleanup "$module"
                ;;
            *)
                echo "Unsupported workspace pipeline step: $step" >&2
                exit 1
                ;;
        esac
    done

    if [ "$has_pending_base_image_state" -eq 1 ]; then
        clear_workspace_events
        reset_base_image_state
    fi
}

# Every repo passed every step on the candidate: the move commits, its backups go, and nothing is put back after.
commit_jdk_move_after_the_module_loop() {
    [ -n "$jdk_candidate" ] || return 0
    commit_jdk_move
    echo "✓ Every listed repo moved from JDK $jdk_current to JDK $jdk_candidate"
    jdk_current="$jdk_candidate"
    jdk_candidate=""
    jdk_published_on_candidate=0
}

# Only a run that both updates and builds moves the JDK version, so every other flow sees the repos on one version.
pipeline_moves_jdk() {
    pipeline_includes_step update "$@" && { pipeline_includes_step build "$@" || pipeline_includes_step rebuild "$@"; }
}

# A hard kill can leave a move's backups behind; the next update puts them back before anything else.
recover_interrupted_jdk_move() {
    jdk_move_entries_exist || return 0
    print_header "Putting back what an interrupted JDK move wrote in" "the listed repos"
    restore_jdk_move_entries
}

# Picks this run's candidate and prepares it: installs its JDK beside the current one, and has Gradle write its daemon file once, in the first listed repo. A
# candidate that can't be prepared (Adoptium or Gradle's toolchain service unreachable, say) is held back, and the run carries on without it.
prepare_jdk_move() {
    local first_repo uncommitted status

    jdk_current=$(workspace_jdk_version "$modules") || exit 1
    [ -n "$jdk_current" ] || return 0
    keeping_jdk_summary_lines choose_jdk_candidate "$modules" "$jdk_current" || exit 1
    [ -n "$jdk_candidate" ] || return 0
    first_repo=$(listed_repos "$modules" | head -n 1)
    print_header "Preparing the move to JDK $jdk_candidate in" "$first_repo"
    uncommitted=$(repos_with_uncommitted_daemon_files)
    if [ -n "$uncommitted" ]; then
        hold_back_unprepared_jdk_move "the daemon file has uncommitted changes in $uncommitted"
        return 0
    fi
    if ensure_workspace_requirements install-jdk "$jdk_candidate"; then status=0; else status=$?; fi
    if [ "$status" -eq "$jdk_verification_failed" ]; then
        echo "JDK $jdk_candidate failed verification (see the message above), so nothing was installed and the update stops: this is no routine hold. Check Adoptium's announcements before anything else; don't override it." >&2
        jdk_candidate=""
        exit 1
    fi
    if [ "$status" -ne 0 ]; then
        hold_back_unprepared_jdk_move "its JDK couldn't be installed (see the output above)"
        return 0
    fi
    if ! write_jdk_candidate_daemon_file "$first_repo" "$jdk_candidate"; then
        restore_jdk_move_entries
        hold_back_unprepared_jdk_move "Gradle couldn't write its daemon file in $first_repo (updateDaemonJvm, see the output above)"
    fi
}

# The listed repos whose daemon file has uncommitted changes, which a move would mix with its own.
repos_with_uncommitted_daemon_files() {
    local repo

    for repo in $(listed_repos "$modules"); do
        if daemon_file_uncommitted "$repo"; then printf '%s ' "$repo"; fi
    done
}

hold_back_unprepared_jdk_move() {
    hold_jdk_move "Holding back JDK $jdk_candidate: $1; every repo stays on JDK $jdk_current"
    jdk_candidate=""
}

# An update step or a build failed on the candidate: every repo goes back to the current JDK version, the summaries start again, and the module loop runs again without it.
hold_back_failed_jdk_move() {
    local file

    cd "$start_dir"
    restore_jdk_move_entries
    hold_jdk_move "Holding back JDK $jdk_candidate: the $jdk_candidate_failed_step failed on it in $jdk_candidate_failed_in (see its output above); every repo stays on JDK $jdk_current; to stop retrying until a date, add \`jdk $jdk_candidate YYYY-MM-DD reason\` to policy/version-holds.txt"
    jdk_candidate=""
    jdk_candidate_failed_in=""
    jdk_candidate_failed_step=""
    # The licence-audit runner may have been reinstalled for the candidate, so it is prepared again on the current JDK version.
    license_audit_runner_ready=0
    for file in "$pipeline_update_summary_file" "$pipeline_internal_update_summary_file" "$pipeline_build_summary_file" "${pipeline_build_summary_file:+$pipeline_build_summary_file.totals}"; do
        if [ -n "$file" ]; then : > "$file"; fi
    done
    # The warnings summary covers only the pass that counts.
    if [ -n "$pipeline_problems_reports_dir" ]; then find "$pipeline_problems_reports_dir" -mindepth 1 -delete; fi
    clear_workspace_events
    reset_base_image_state
}

run_execute_pipeline() {
    shift 2
    local steps=("$@")
    local module
    local original_summary_file="$summary_file"
    local pipeline_started_at="$SECONDS"
    local modules_started_at
    local module_started_at

    validate_execute_steps "${steps[@]}"
    validate_workspace_recipes "${steps[@]}"
    if pipeline_includes_step update "${steps[@]}"; then
        # Up front, so a malformed override fails the run, rather than reading as a Java image whose digests can't be read when a JDK move is checked.
        active_release_age_override "" "" >/dev/null || exit 1
    fi

    # Before the requirements step, whose JDK install reports the builds it holds back or lets in early.
    jdk_held_lines=""
    jdk_allowed_lines=""
    if pipeline_includes_step update "${steps[@]}"; then
        if ! take_lock "$update_lock"; then
            echo "Another \`just update-workspace\` is running (see above); rerun once it finishes" >&2
            exit 1
        fi
        recover_interrupted_jdk_move
        ensure_workspace_requirements update
    elif execute_requires_workspace_requirements "${steps[@]}"; then
        ensure_workspace_requirements check
    fi
    if pipeline_moves_jdk "${steps[@]}"; then
        prepare_jdk_move
    fi

    # Summaries only need to survive this run, so they are plain temp files cleaned up by cleanup().
    pipeline_update_summary_file=""
    pipeline_release_age_allowed_file=""
    pipeline_internal_update_summary_file=""
    if pipeline_includes_step update "${steps[@]}"; then
        pipeline_update_summary_file="$(mktemp "${TMPDIR:-/tmp}/workspace-update-summary.XXXXXX")"
        pipeline_release_age_allowed_file="$(mktemp "${TMPDIR:-/tmp}/workspace-release-age-allowed.XXXXXX")"
        export WORKSPACE_SCAN_RUN="${pipeline_update_summary_file##*/}"
    fi
    if pipeline_includes_step update-internal "${steps[@]}"; then
        pipeline_internal_update_summary_file="$(mktemp "${TMPDIR:-/tmp}/workspace-internal-update-summary.XXXXXX")"
    fi
    pipeline_build_summary_file=""
    if pipeline_includes_step build "${steps[@]}" || pipeline_includes_step rebuild "${steps[@]}"; then
        pipeline_build_summary_file="$(mktemp "${TMPDIR:-/tmp}/workspace-build-summary.XXXXXX")"
    fi
    pipeline_problems_reports_dir=""
    if [ -n "$pipeline_update_summary_file$pipeline_internal_update_summary_file$pipeline_build_summary_file" ]; then
        pipeline_problems_reports_dir="$(mktemp -d "${TMPDIR:-/tmp}/workspace-problems-reports.XXXXXX")"
        # The recipes' own scripts keep the report of each Gradle invocation but their last (build-warnings.sh keep).
        export WORKSPACE_PROBLEMS_REPORTS_DIR="$pipeline_problems_reports_dir"
    fi

    modules_started_at="$SECONDS"
    while :; do
        for module in $modules; do
            module_started_at="$SECONDS"
            module_tests_run_now=""
            run_module_pipeline "$module" "${steps[@]}"
            [ -z "$jdk_candidate_failed_in" ] || break
            if [ -n "$pipeline_build_summary_file" ]; then
                record_module_build_summary "$module" $((SECONDS - module_started_at))
            fi
        done
        [ -n "$jdk_candidate_failed_in" ] || break
        hold_back_failed_jdk_move
    done
    commit_jdk_move_after_the_module_loop
    if pipeline_includes_step cleanup "${steps[@]}"; then
        ensure_workspace_requirements remove-unneeded-jdks
        prune_workspace_gradle_daemon_logs
    fi

    if [ -n "$pipeline_update_summary_file" ]; then
        summary_file="$pipeline_update_summary_file"
        append_unused_release_age_names "$summary_file" "$pipeline_release_age_allowed_file"
        print_summary_box "UPDATE SUMMARY" "No upgrade-related changes detected." print_update_summary
    fi
    if [ -n "$pipeline_internal_update_summary_file" ]; then
        summary_file="$pipeline_internal_update_summary_file"
        print_summary_box "INTERNAL UPDATE SUMMARY" "No internal dependency changes detected."
    fi
    if [ -n "$pipeline_build_summary_file" ]; then
        print_build_summary $((modules_started_at - pipeline_started_at)) $((SECONDS - pipeline_started_at))
    fi
    if [ -n "$pipeline_problems_reports_dir" ]; then
        print_warnings_summary
    fi

    summary_file="$original_summary_file"
}

# Every name --skip-release-age-for can take in an update of the listed repos, one per line: each library (group:artifact) and plugin id in their version
# catalogs, in the forms module = "…" and id = "…", each key of a container-versions.properties, each Java base image repository, gradle and jdk.
release_age_names_updated() {
    local repo

    printf '%s\n' gradle "$jdk_release_age_name"
    for repo in $(listed_repos "$modules"); do
        if [ -f "$start_dir/$repo/gradle/libs.versions.toml" ]; then
            sed -nE 's/.*[{,[:space:]](module|id)[[:space:]]*=[[:space:]]*"([^"]+)".*/\2/p' "$start_dir/$repo/gradle/libs.versions.toml"
        fi
        if [ -f "$start_dir/$repo/container-versions.properties" ]; then
            sed -nE 's/^([A-Za-z0-9_.-]+)=.*/\1/p' "$start_dir/$repo/container-versions.properties"
        fi
        if [ -f "$start_dir/$repo/gradle.properties" ]; then
            property_value "$start_dir/$repo/gradle.properties" dockerBaseImageRepository
        fi
    done
}

# Reads update-workspace's flags (release-age.sh) before anything runs, and refuses a name no listed repo updates, so a typo fails at once rather than after a
# whole update. Sets the build step and the release-age variables every step reads, overwriting any value inherited.
parse_update_workspace_flags() {
    local unknown

    release_age_parse_flags "--no-cache --minimum-release-age --jvm-minimum-release-age --skip-release-age-for" "$@" || exit 1
    unknown=$(release_age_names_updated | release_age_unknown_names)
    if [ -n "$unknown" ]; then
        echo "--skip-release-age-for: no repo updates $(printf '%s\n' "$unknown" | sed "s/.*/'&'/" | paste -sd, - | sed 's/,/, /g') (a name is a library's group:artifact or a plugin id, as module = \"…\" or id = \"…\" in a listed repo's gradle/libs.versions.toml; gradle; a key in a container-versions.properties; jdk; or a Java base image's dockerBaseImageRepository)" >&2
        exit 1
    fi
    update_build_step=build
    [ "$release_age_flag_no_cache" -eq 0 ] || update_build_step=rebuild
    export WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS="$release_age_flag_minimum_seconds"
    export WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS="$release_age_flag_jvm_minimum_seconds"
    export WORKSPACE_SKIP_RELEASE_AGE_FOR="$release_age_flag_names"
}

case "$command_name" in
    license-audit)
        ensure_workspace_requirements check
        run_step_license_audit
        ;;
    license-audit-compact)
        ensure_workspace_requirements check
        run_step_license_audit 1
        ;;
    execute)
        run_execute_pipeline "$@"
        echo ""
        echo "✓ Workspace pipeline completed successfully!"
        ;;
    update-workspace)
        # The maintenance pass: update, build (or rebuild, with --no-cache), publish, audit licences and clean up.
        parse_update_workspace_flags "${@:3}"
        run_execute_pipeline "$command_name" "$modules" update "$update_build_step" publish license-audit-compact cleanup
        echo ""
        echo "✓ Workspace pipeline completed successfully!"
        ;;
    install)
        module=""
        parse_jdk_install_flags "${@:3}"
        ensure_workspace_requirements install
        for module in $modules; do
            if [ -d "$start_dir/$module/.git" ]; then
                print_header "Skipping clone for" "$module"
                echo "✓ $module already exists"
                continue
            fi

            print_header "Cloning" "$module"
            cd "$start_dir"
            git clone "git@github.com:sollecitom/$module.git"
            echo "✓ $module cloned"
        done
        # The JDK version is named by the repos' own files, so a fresh workspace can only install it once it has cloned the repos.
        ensure_workspace_requirements install-jdk-version

        (
            cd "$start_dir"
            just build-workspace
        )

        echo ""
        echo "✓ All modules installed successfully!"
        ;;
    reinstall)
        module=""
        # Before anything is removed, so a wrong flag removes nothing.
        parse_jdk_install_flags "${@:3}"
        for module in $modules; do
            if [ -d "$start_dir/$module" ]; then
                print_header "Removing" "$module"
                rm -rf "$start_dir/$module"
                echo "✓ $module removed"
            fi
        done

        bash "$start_dir/scripts/workspace.sh" install "$modules" "${@:3}"

        echo ""
        echo "✓ All modules reinstalled successfully!"
        ;;
    *)
        echo "Unknown command: $command_name" >&2
        exit 1
        ;;
esac
