#!/usr/bin/env bash
# The JDK version: the toolchainVersion that every listed repo's gradle/gradle-daemon-jvm.properties names. Gradle writes the file (updateDaemonJvm), its daemon
# runs on it, and the Gradle conventions read it for the compile toolchain, the Kotlin JVM target and the test JVMs. The listed repos are the pipeline's module
# list, which the justfile passes on; a repo left out of it (facts) is never checked, installed for or moved.
#
# Sourced by ensure-workspace-requirements.sh, workspace.sh and run-license-audit.sh, after they set workspace_root.

readonly daemon_jvm_properties_path="gradle/gradle-daemon-jvm.properties"
readonly jdk_vendor="ADOPTIUM"
# What a JDK move writes is backed up here, one entry per file under a folder per repo, until the move commits or is put back (see jdk-move.sh).
jdk_move_dir="$workspace_root/.workspace-run-state/jdk-move"
jdk_holds_file="$workspace_root/policy/version-holds.txt"
jdk_release_age_overrides_file="$workspace_root/policy/release-age-overrides.txt"
# JDK builds and Java base image digests have a minimum release age of their own, --jvm-minimum-release-age, none unless a run sets one (release-age.sh).
# The one place it is applied to a JDK build is jdk_release_age_hold; --skip-release-age-for=jdk takes a young build now, lifting the age only: signatures,
# checksums, holds, Gradle's Java cap and every other check still apply.
source "$(dirname "${BASH_SOURCE[0]}")/release-age.sh"
# The name --skip-release-age-for takes for JDK builds, and for the JDK majors a young first GA build holds back.
readonly jdk_release_age_name="jdk"
readonly adoptium_api="https://api.adoptium.net/v3"
# Every request the JDK scripts make stays on HTTPS, redirects included.
https_only_curl=(curl -fsSL --proto '=https' --proto-redir '=https')

# Takes a lock: a symbolic link naming the owner's process id, which one atomic step creates. A lock whose owner still runs is refused. A lock whose owner
# has exited is taken over under a guard, itself a lock taken in one step, so of two runs finding it at once only one removes it: the other is refused, as
# is a run that finds the lock taken again once it holds the guard. A refusal names the lock's path.
take_lock() {
    local lock="$1"
    local guard="$1.takeover"
    local owner status=1

    mkdir -p "$(dirname "$lock")"
    ! ln -s "$$" "$lock" 2>/dev/null || return 0
    owner=$(readlink "$lock" 2>/dev/null)
    if [[ "$owner" =~ ^[0-9]+$ ]] && kill -0 "$owner" 2>/dev/null; then
        echo "The lock $lock is held by process $owner, which is still running" >&2
        return 1
    fi
    if ! ln -s "$$" "$guard" 2>/dev/null; then
        echo "Another process is taking over the lock $lock, left by an exited process (delete $guard if no other run is going)" >&2
        return 1
    fi
    [ "$(readlink "$lock" 2>/dev/null)" != "$owner" ] || rm -f "$lock"
    if ln -s "$$" "$lock" 2>/dev/null; then status=0; else echo "The lock $lock was taken by another run meanwhile" >&2; fi
    rm -f "$guard"
    return "$status"
}

# Drops a lock this process holds.
drop_lock() {
    [ "$(readlink "$1" 2>/dev/null)" != "$$" ] || rm -f "$1"
}

# The JDK major named by the daemon file of the repo in the given directory; fails naming the file when it asks for a JDK the workspace can't install.
daemon_jdk_version() {
    local properties="$1/$daemon_jvm_properties_path"
    local vendor version

    if [ ! -f "$properties" ]; then
        echo "$properties is missing: write it with ./gradlew updateDaemonJvm --jvm-version=<major> --jvm-vendor=adoptium" >&2
        return 1
    fi
    vendor=$(sed -n 's/^toolchainVendor=//p' "$properties")
    version=$(sed -n 's/^toolchainVersion=//p' "$properties")
    if [ "$vendor" != "$jdk_vendor" ] || ! [[ "$version" =~ ^[0-9]+$ ]]; then
        echo "$properties asks for a JDK the workspace can't install: vendor '$vendor', version '$version' (expected $jdk_vendor and a major version)" >&2
        return 1
    fi
    printf '%s\n' "$version"
}

# The cloned repos among the given modules, in order; the workspace itself has no daemon file.
listed_repos() {
    local module

    for module in $1; do
        [ "$module" != workspace ] || continue
        [ -d "$workspace_root/$module" ] || continue
        printf '%s\n' "$module"
    done
}

# Each listed repo with the JDK version its daemon file names, as "repo version".
listed_repo_jdk_versions() {
    local repo version

    for repo in $(listed_repos "$1"); do
        version=$(daemon_jdk_version "$workspace_root/$repo") || return 1
        printf '%s %s\n' "$repo" "$version"
    done
}

# Whether an interrupted JDK move left any complete backup entry behind (a temporary file left without its rename doesn't count).
jdk_move_entries_exist() {
    compgen -G "$jdk_move_dir/*/*.entry" >/dev/null
}

# The JDK version every listed repo names, or nothing before any is cloned. Refuses while an interrupted move's entries remain, or when repos name different
# versions, naming each repo with its version and saying what fixes it.
workspace_jdk_version() {
    local versions distinct listing

    versions=$(listed_repo_jdk_versions "$1") || return 1
    distinct=$(printf '%s\n' "$versions" | awk 'NF { print $2 }' | sort -u)
    listing=$(printf '%s\n' "$versions" | awk 'NF { printf "%s%s %s", separator, $1, $2; separator = ", " }')
    if jdk_move_entries_exist; then
        if [ "$(printf '%s\n' "$distinct" | grep -c .)" -gt 1 ]; then
            echo "An interrupted JDK move left the repos on different JDK versions ($listing). Run \`just update-workspace\`: it first puts back what the move wrote, then carries on." >&2
        else
            echo "An interrupted JDK move left its backups in $jdk_move_dir. Run \`just update-workspace\`: it first puts back what the move wrote, then carries on." >&2
        fi
        return 1
    fi
    if [ "$(printf '%s\n' "$distinct" | grep -c .)" -gt 1 ]; then
        echo "The listed repos name different JDK versions in $daemon_jvm_properties_path ($listing), and no interrupted JDK move is left to put back. Fix these files by hand, so they all name one version: $(different_daemon_files "$versions")" >&2
        return 1
    fi
    printf '%s\n' "$distinct"
}

# The daemon files of the repos naming a version other than the most common one, or all of them when no version is the most common.
different_daemon_files() {
    printf '%s\n' "$1" | awk -v path="$daemon_jvm_properties_path" -v root="$workspace_root" '
        NF { repos[NR] = $1; versions[NR] = $2; count[$2]++ }
        END {
            for (version in count) { if (count[version] > best) { best = count[version]; common = version; tied = 0 } else if (count[version] == best) { tied = 1 } }
            for (i = 1; i <= NR; i++) { if (tied || versions[i] != common) { printf "%s%s/%s/%s (%s)", separator, root, repos[i], path, versions[i]; separator = ", " } }
        }'
}

# Today as YYYY-MM-DD in UTC.
jdk_today() { date -u +%F; }

# The reason of an unexpired override letting a JDK build be adopted before the minimum release age; nothing when none applies. An expired override is
# reported and ignored; a malformed one fails, so a damaged override never lets anything in. Format: jdk <major> <release name> <until> <reason>.
jdk_release_age_override() {
    local major="$1"
    local release="$2"
    local kind line_major line_release until reason

    [ -f "$jdk_release_age_overrides_file" ] || return 0
    while read -r kind line_major line_release until reason; do
        [ "$kind" = jdk ] || continue
        if ! [[ "$line_major" =~ ^[0-9]+$ && "$line_release" =~ ^jdk-[0-9][0-9.+]*$ && "$until" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && -n "$reason" ]] || [[ "$line_release" != "jdk-$line_major"[.+]* ]]; then
            echo "Malformed line in $jdk_release_age_overrides_file: $kind $line_major $line_release $until $reason (expected: jdk major release-name YYYY-MM-DD reason)" >&2
            return 1
        fi
        [ "$line_major" = "$major" ] && [ "$line_release" = "$release" ] || continue
        if [[ "$(jdk_today)" > "$until" ]]; then
            echo "Release age override for JDK build $release expired on $until; remove it from $jdk_release_age_overrides_file" >&2
        else
            printf '%s\n' "$reason"
        fi
    done < <(grep -Ev '^[[:space:]]*(#|$)' "$jdk_release_age_overrides_file")
}

# The one rule for a JDK build's age: nothing, and success, when the run sets no JVM minimum release age, when Adoptium published the build at least that long
# ago, or when an override allows it; status 3 when only this run's --skip-release-age-for=jdk lets it in, which the caller reports once it takes the build
# (reporting nothing for a build something else then holds back); otherwise when it becomes adoptable and how to take it now, and failure. Fails with status 2
# on a malformed override, even when the name is given.
jdk_release_age_hold() {
    local major="$1"
    local release="$2"
    local published="$3"
    local minimum override

    minimum=$(release_age_jvm_minimum_seconds) || return 2
    [ "$minimum" -gt 0 ] && [ $(( published + minimum )) -gt "$(date -u +%s)" ] || return 0
    override=$(jdk_release_age_override "$major" "$release") || return 2
    if [ -n "$override" ]; then
        echo "Allowing JDK build $release before its minimum release age: $override" >&2
        return 0
    fi
    if release_age_skipped_for "$jdk_release_age_name"; then
        return 3
    fi
    release_age_held_clause published "$published" "$minimum" "$jdk_release_age_name"
    return 1
}

# Prints a line for the update summary about a JDK build, held back or let in early, and, when the update asks for them through
# WORKSPACE_JDK_SUMMARY_LINES_FILE, adds it to that file, which outlives the subshell or the process reporting it.
report_jdk_summary_line() {
    echo "$1" >&2
    [ -z "${WORKSPACE_JDK_SUMMARY_LINES_FILE:-}" ] || printf '%s\n' "$1" >> "$WORKSPACE_JDK_SUMMARY_LINES_FILE"
}

# When the hold on a JDK major ends, and why, from an unexpired `jdk <major> <until> <reason>` line in the holds file; nothing when none applies. An expired hold
# is reported; a malformed jdk line fails.
jdk_hold() {
    local major="$1"
    local kind line_major until reason

    [ -f "$jdk_holds_file" ] || return 0
    while read -r kind line_major until reason; do
        [ "$kind" = jdk ] || continue
        if ! [[ "$line_major" =~ ^[0-9]+$ && "$until" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && -n "$reason" ]]; then
            echo "Malformed line in $jdk_holds_file: '$kind $line_major $until $reason' (expected: jdk major YYYY-MM-DD reason)" >&2
            return 1
        fi
        [ "$line_major" = "$major" ] || continue
        if [[ "$(jdk_today)" > "$until" ]]; then
            echo "Hold on JDK $major expired on $until; remove it from $jdk_holds_file." >&2
            continue
        fi
        printf 'until %s (%s)\n' "$until" "$reason"
    done < <(grep -Ev '^[[:space:]]*(#|$)' "$jdk_holds_file")
}

# The Gradle version a repo's wrapper downloads.
wrapper_gradle_version() {
    sed -n 's/^distributionUrl=//p' "$1/gradle/wrapper/gradle-wrapper.properties" | sed 's/\\//g' | sed -nE 's#.*/gradle-([^/]+)-(all|bin)\.zip$#\1#p'
}

# The lowest Gradle version among the listed repos' wrappers.
lowest_gradle_version() {
    local repo

    for repo in $(listed_repos "$1"); do
        wrapper_gradle_version "$workspace_root/$repo"
    done | sort -V | head -n 1
}

# The Java compatibility page in a Gradle version's -all distribution, if it's downloaded.
gradle_compatibility_page() {
    local version="$1"

    compgen -G "${GRADLE_USER_HOME:-$HOME/.gradle}/wrapper/dists/gradle-$version-all/*/gradle-$version/docs/userguide/compatibility.md" | head -n 1
}

# The highest Java version the given Gradle version lists for running Gradle: the rows of its distribution's Java Compatibility table whose third column reads
# “X and after”, with X no later than that version. Prints why when it can't tell, and fails.
gradle_java_cap() {
    local version="$1"
    local page cap

    page=$(gradle_compatibility_page "$version")
    if [ -z "$page" ]; then
        echo "the distribution of Gradle $version isn't downloaded, so its Java compatibility table can't be read"
        return 1
    fi
    cap=$(java_cap_from_compatibility_table "$version" < "$page")
    if ! [[ "$cap" =~ ^[0-9]+$ ]]; then
        echo "Gradle $version's Java compatibility table lists no Java version for running Gradle that this check can read"
        return 1
    fi
    printf '%s\n' "$cap"
}

# The Java Compatibility table's cap, read from Gradle's compatibility page on stdin, for the given Gradle version.
java_cap_from_compatibility_table() {
    awk -v gradle="$1" '
        function trim(text) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", text); return text }
        # Whether version a is no later than version b, comparing numeric parts in order.
        function no_later(a, b,    pa, pb, n, i, x, y) {
            n = split(a, pa, "."); if (split(b, pb, ".") > n) n = length(pb)
            for (i = 1; i <= n; i++) { x = (i in pa) ? pa[i] + 0 : 0; y = (i in pb) ? pb[i] + 0 : 0; if (x != y) return x < y }
            return 1
        }
        /^\*\*Java Compatibility\*\*[[:space:]]*$/ { in_section = 1; next }
        in_section && /^\|/ { in_table = 1 }
        in_table && !/^\|/ { exit }
        in_table {
            split($0, cells, "|")
            java = trim(cells[2]); running = trim(cells[4])
            if (java !~ /^[0-9]+$/ || running !~ /^[0-9]+(\.[0-9]+)* and after$/) next
            sub(/ and after$/, "", running)
            if (no_later(running, gradle) && java + 0 > cap) cap = java + 0
        }
        END { if (cap) print cap }
    '
}

# The JDK majors Adoptium has released, highest first.
adoptium_available_majors() {
    "${https_only_curl[@]}" "$adoptium_api/info/available_releases" | jq -er '.available_releases | map(select(type == "number" and . == floor and . > 0)) | sort | reverse | .[]'
}

# Adoptium's macOS architecture name for this machine.
adoptium_architecture() {
    case "$(uname -m)" in
        arm64|aarch64) echo aarch64 ;;
        x86_64) echo x64 ;;
        *) echo "Unsupported architecture for Adoptium JDKs: $(uname -m)" >&2; return 1 ;;
    esac
}

# Adoptium's GA JDK builds of a major for this machine, in the given order (ASC or DESC), as "release-name published-epoch-seconds link signature-link" lines.
# An entry is kept only when its links are exactly the ones its release name gives, on the release's GitHub tag, with the asset name
# OpenJDK<major>U-jdk_<arch>_mac_hotspot_<version>.tar.gz, so nothing else reaches a path or a download; any other entry is skipped, and named. The tag's
# `+` is written %2B, the only `%` a link can hold.
adoptium_jdk_builds() {
    local major="$1"
    local order="$2"
    local architecture

    architecture=$(adoptium_architecture) || return 1
    "${https_only_curl[@]}" "$adoptium_api/assets/feature_releases/$major/ga?os=mac&architecture=$architecture&image_type=jdk&vendor=eclipse&sort_order=$order&page_size=20" \
        | jq -r '.[] | [.release_name, (.binaries[0].updated_at | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 | floor | tostring), .binaries[0].package.link, .binaries[0].package.signature_link] | map(tostring) | join(" ")' \
        | awk -v major="$major" -v architecture="$architecture" '
            function expected_link(release,    version, tag, asset) {
                version = substr(release, 5); tag = release; asset = version
                gsub(/\+/, "%2B", tag); gsub(/\+/, "_", asset)
                return "https://github.com/adoptium/temurin" major "-binaries/releases/download/" tag "/OpenJDK" major "U-jdk_" architecture "_mac_hotspot_" asset ".tar.gz"
            }
            NF == 4 && $1 ~ ("^jdk-" major "([.+][0-9]+)*$") && $2 ~ /^[0-9]+$/ && $3 == expected_link($1) && $4 == expected_link($1) ".sig" && $0 !~ /\.\./ { print; next }
            { print "Skipping a malformed Adoptium build entry: " substr($0, 1, 200) > "/dev/stderr" }'
}

# Why the given major can't be the candidate, or nothing when it can; jdk_candidate_image_tag_hold and jdk_candidate_image_hold, which the caller defines,
# decide whether every service has an image tag for it, and a digest of that tag it may pin. Whether the tag exists is checked before the first GA build's
# age, so a line saying how to take a young build now never names a major that the flag still couldn't move. A major held for its first GA build's age is
# checked for its services' digests too, and the line names every flag that takes them all now (jdk_age_hold_with_image_holds). Fails on a malformed hold or
# override.
jdk_candidate_hold_reason() {
    local major="$1"
    local modules="$2"
    local gradle="$3"
    local cap="$4"
    local cap_reason="$5"
    local hold first_ga release published age_hold status repo image_hold

    if [ -n "$cap_reason" ]; then
        printf '%s\n' "$cap_reason"
        return 0
    fi
    if [ "$major" -gt "$cap" ]; then
        printf 'Gradle %s lists Java up to %s for running Gradle\n' "$gradle" "$cap"
        return 0
    fi
    hold=$(jdk_hold "$major") || return 1
    if [ -n "$hold" ]; then
        printf 'held %s in %s\n' "$hold" "$jdk_holds_file"
        return 0
    fi
    for repo in $(listed_repos "$modules"); do
        image_hold=$(jdk_candidate_image_tag_hold "$repo" "$major")
        if [ -n "$image_hold" ]; then
            printf '%s\n' "$image_hold"
            return 0
        fi
    done
    first_ga=$(adoptium_jdk_builds "$major" ASC | head -n 1)
    read -r release published _ <<< "$first_ga"
    if [ -z "$release" ]; then
        printf "Adoptium's first GA build of it can't be read\n"
        return 0
    fi
    age_hold=$(jdk_release_age_hold "$major" "$release" "$published") && status=0 || status=$?
    [ "$status" -ne 2 ] || return 1
    if [ "$status" -eq 1 ]; then
        jdk_age_hold_with_image_holds "$release" "$age_hold" "$modules" "$major"
        return 0
    fi
    for repo in $(listed_repos "$modules"); do
        image_hold=$(jdk_candidate_image_hold "$repo" "$major")
        if [ -n "$image_hold" ]; then
            printf '%s\n' "$image_hold"
            return 0
        fi
    done
    [ "$status" -ne 3 ] || report_jdk_summary_line "$(release_age_allowing_line "JDK build $release" "$jdk_release_age_name")"
}

# The reason a major is held for its first GA build's age, with each service's digest held for its age too: the line ends with the one flag that takes them all
# now, naming jdk and each such image, as in --skip-release-age-for=jdk,eclipse-temurin.
jdk_age_hold_with_image_holds() {
    local release="$1"
    local age_hold="$2"
    local modules="$3"
    local major="$4"
    local hint_prefix="; to take it now, add --skip-release-age-for="
    local names="$jdk_release_age_name" reasons="" repo image_hold name

    for repo in $(listed_repos "$modules"); do
        image_hold=$(jdk_candidate_image_hold "$repo" "$major")
        case "$image_hold" in
            *"$hint_prefix"*)
                name="${image_hold##*"$hint_prefix"}"
                case ",$names," in *",$name,"*) ;; *) names="$names,$name" ;; esac
                reasons="$reasons; ${image_hold%"$hint_prefix"*}" ;;
        esac
    done
    printf 'its first GA build, %s, is too young: %s%s%s%s\n' "$release" "${age_hold%"$hint_prefix"*}" "$reasons" "$hint_prefix" "$names"
}

# Fails, naming the line, on any malformed jdk line in the holds or the overrides file, whichever major it names, so a damaged line is found on the first run
# rather than the run that would have needed it.
validate_jdk_policy_lines() {
    jdk_hold 0 >/dev/null || return 1
    jdk_release_age_override 0 jdk-0 >/dev/null || return 1
}

# Picks the JDK version to move to in this run, once: the highest major Adoptium has released that's newer than the current one, no higher than Gradle's cap
# (the lowest Gradle version among the listed repos), old enough, not held, and one every service may pin an image for. Sets jdk_candidate (empty when none
# qualifies) and adds a “Holding back JDK …” line to jdk_held_lines for each newer major passed over, printing each. Fails on a malformed hold or override.
choose_jdk_candidate() {
    local modules="$1"
    local current="$2"
    local majors major gradle cap="" cap_reason="" reason

    jdk_candidate=""
    validate_jdk_policy_lines || return 1
    majors=$(adoptium_available_majors) || { hold_jdk_move "Holding back JDK moves: Adoptium's list of available releases can't be read"; return 0; }
    gradle=$(lowest_gradle_version "$modules")
    cap=$(gradle_java_cap "$gradle") || { cap_reason="$cap"; cap=""; }
    for major in $majors; do
        [ "$major" -gt "$current" ] || break
        reason=$(jdk_candidate_hold_reason "$major" "$modules" "$gradle" "$cap" "$cap_reason") || return 1
        if [ -z "$reason" ]; then
            jdk_candidate="$major"
            return 0
        fi
        hold_jdk_move "Holding back JDK $major: $reason"
    done
}

# Prints a JDK hold line and keeps it for the update summary.
hold_jdk_move() {
    echo "$1" >&2
    keep_jdk_held_line "$1"
}

# Keeps a JDK hold line for the update summary.
keep_jdk_held_line() {
    jdk_held_lines="${jdk_held_lines:+$jdk_held_lines
}$1"
}
