#!/usr/bin/env bash
# The minimum release age: how long a release must have been published before an update adopts it, so a malicious release can be found and pulled first
# (Trivy 0.69.4 to 0.69.6 were malicious on Docker Hub from 19 to 23 March 2026). There is none unless a run asks for one:
#   --minimum-release-age=<duration>        libraries, Gradle plugins, Gradle and container images   WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS
#   --jvm-minimum-release-age=<duration>    JDK builds and Java base image digests                    WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS
#   --skip-release-age-for=<name>[,<name>…] takes the named releases now, whatever their age          WORKSPACE_SKIP_RELEASE_AGE_FOR
# The entry point parses the flags once (release_age_parse_flags) into whole seconds and a sorted list of names, and exports the variables; each update step
# reads them. A name lifts the age only: holds, checksums, signatures and every other check still apply.
#
# Every line holding a release back for its age starts with "Holding back", which the workspace update collects into its summary, and names the UTC time the
# release becomes adoptable as "until YYYY-MM-DD HH:MM UTC", from which the summary works out the time left (release_age_with_time_left). It ends with the flag
# that takes it now (release_age_hint). Each release a name lets in is reported with release_age_allowing_line.
#
# Sourced by the workspace's scripts (through jdk-version.sh) and by each repo's update scripts, with bash 3.2 or later and jq.

# The most seconds a minimum release age can be: what fits the variables' ten digits, which every update step reads (ReleaseAgePolicy too).
readonly release_age_most_seconds=9999999999

# The whole seconds in a duration: <n>d, <n>h or <n>m (a whole number with its unit), or 0 for none, of at most release_age_most_seconds. Prints nothing and
# fails otherwise.
release_age_seconds_of() {
    local number seconds

    if [ "$1" = 0 ]; then
        printf '0\n'
        return 0
    fi
    [[ "$1" =~ ^([0-9]{1,9})([dhm])$ ]] || return 1
    number=$(( 10#${BASH_REMATCH[1]} ))
    case "${BASH_REMATCH[2]}" in
        d) seconds=$(( number * 24 * 60 * 60 )) ;;
        h) seconds=$(( number * 60 * 60 )) ;;
        m) seconds=$(( number * 60 )) ;;
    esac
    [ "$seconds" -le "$release_age_most_seconds" ] || return 1
    printf '%s\n' "$seconds"
}

# A duration in seconds as at most two units of days, hours and minutes, rounded up at the smallest unit shown so it never reads less than it is, a trailing
# zero unit dropped: 4d 21h, 6d, 5h 10m, 3h, 12m.
release_age_duration_text() {
    local seconds="$1" minutes hours

    minutes=$(( (seconds + 59) / 60 ))
    if [ "$minutes" -ge $(( 24 * 60 )) ]; then
        hours=$(( (seconds + 3599) / 3600 ))
        release_age_units "$(( hours / 24 ))" d "$(( hours % 24 ))" h
    elif [ "$minutes" -ge 60 ]; then
        release_age_units "$(( minutes / 60 ))" h "$(( minutes % 60 ))" m
    else
        printf '%sm\n' "$minutes"
    fi
}

release_age_units() {
    if [ "$3" -eq 0 ]; then printf '%s%s\n' "$1" "$2"; else printf '%s%s %s%s\n' "$1" "$2" "$3" "$4"; fi
}

# A time in epoch seconds as YYYY-MM-DD HH:MM UTC, the same with GNU and BSD tools. release_age_until_time rounds up to the minute, so the time a release
# becomes adoptable is never shown early; release_age_epoch_of reads either back.
release_age_utc_time() { jq -rn --argjson seconds "$1" '$seconds | floor | strftime("%Y-%m-%d %H:%M UTC")'; }
release_age_until_time() { release_age_utc_time "$(( ($1 + 59) / 60 * 60 ))"; }
release_age_epoch_of() { jq -rn --arg time "$1" '$time | sub(" UTC$"; "") | strptime("%Y-%m-%d %H:%M") | mktime'; }

# This run's minimum release age of libraries, plugins, Gradle and container images, and of JDK builds and Java base images, in seconds: 0 when the entry point
# set none. Fails, naming the variable, on anything but a whole number.
release_age_minimum_seconds() { release_age_seconds_in WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS; }
release_age_jvm_minimum_seconds() { release_age_seconds_in WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS; }

release_age_seconds_in() {
    local value="${!1:-}"

    if [ -z "$value" ]; then
        printf '0\n'
    elif [[ "$value" =~ ^[0-9]{1,10}$ ]]; then
        printf '%s\n' "$(( 10#$value ))"
    else
        echo "$1 must be a whole number of seconds, not '$value'" >&2
        return 1
    fi
}

# Whether this run takes the release of the given name now, whatever its age: the name is one of WORKSPACE_SKIP_RELEASE_AGE_FOR's, exactly.
release_age_skipped_for() {
    case ",${WORKSPACE_SKIP_RELEASE_AGE_FOR:-}," in
        *",$1,"*) return 0 ;;
    esac
    return 1
}

# How to take a release held back for its age now, which ends every line holding one back; and the line reporting a release a name let in.
release_age_hint() { printf 'to take it now, add --skip-release-age-for=%s\n' "$1"; }
release_age_allowing_line() { printf 'Allowing %s before its minimum release age: --skip-release-age-for=%s\n' "$1" "$2"; }

# The end of a line holding back, for its age, a release published (or pushed, or first carried: the verb) at the given time: when it becomes adoptable, when it
# was published, the age, and how to take it now. release_age_held_clause <verb> <published epoch seconds> <minimum age in seconds> <name>
release_age_held_clause() {
    printf 'until %s (%s %s; minimum release age %s); %s\n' "$(release_age_until_time "$(( $2 + $3 ))")" "$1" "$(release_age_utc_time "$2")" \
        "$(release_age_duration_text "$3")" "$(release_age_hint "$4")"
}

# The same for a release whose age can't be read, saying why. release_age_unknown_clause <why> <minimum age in seconds> <name>
release_age_unknown_clause() {
    printf 'its age is unknown (%s), so its %s minimum release age can'"'"'t be checked; %s\n' "$1" "$(release_age_duration_text "$2")" "$(release_age_hint "$3")"
}

# A held line as the update summary shows it: the time left before the release becomes adoptable, worked out now from its "until YYYY-MM-DD HH:MM UTC", goes
# before it. Any other line is printed as it is.
release_age_with_time_left() {
    local line="$1" before time after until left

    if ! [[ "$line" =~ ^(.*)until\ ([0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2})\ UTC(.*)$ ]]; then
        printf '%s\n' "$line"
        return 0
    fi
    before="${BASH_REMATCH[1]}" time="${BASH_REMATCH[2]}" after="${BASH_REMATCH[3]}"
    # The match takes the last time; a line holding a release for more than one reason (a JDK major and its image digest) has the earlier ones before it.
    before=$(release_age_with_time_left "$before")
    if ! until=$(release_age_epoch_of "$time" 2>/dev/null) || ! [[ "$until" =~ ^[0-9]+$ ]]; then
        printf '%suntil %s UTC%s\n' "$before" "$time" "$after"
    elif left=$(( until - $(date -u +%s) )) && [ "$left" -gt 0 ]; then
        printf '%sfor %s more, until %s UTC%s\n' "$before" "$(release_age_duration_text "$left")" "$time" "$after"
    else
        printf '%suntil %s UTC (already past)%s\n' "$before" "$time" "$after"
    fi
}

# Parses a command's flags. The first argument lists the flags the command takes, from --no-cache, --minimum-release-age, --jvm-minimum-release-age and
# --skip-release-age-for; the rest are the flags, each one word, in any order. Sets release_age_flag_no_cache (0 or 1), release_age_flag_minimum_seconds,
# release_age_flag_jvm_minimum_seconds (0 unless given) and release_age_flag_names (comma-separated, sorted, each once; the flag may be given more than once).
# Fails, saying why and naming the flags the command takes, on an unknown flag, a value missing or malformed, a duration given twice, an empty name, or names
# with no minimum age to skip. Whether each name names something the command updates is the caller's to check.
release_age_parse_flags() {
    local supported="$1" flag value seconds supported_text names="" minimum_given="" jvm_minimum_given=""
    shift

    supported_text=$(release_age_flags_text ", " $supported)
    release_age_flag_no_cache=0
    release_age_flag_minimum_seconds=0
    release_age_flag_jvm_minimum_seconds=0
    release_age_flag_names=""
    for flag in "$@"; do
        case " $supported " in *" ${flag%%=*} "*) ;; *)
            echo "Unknown flag '$flag' (supported: $supported_text)" >&2
            return 1 ;;
        esac
        value="${flag#*=}"
        case "$flag" in
            --no-cache) release_age_flag_no_cache=1 ;;
            --minimum-release-age|--jvm-minimum-release-age|--skip-release-age-for)
                echo "$flag needs a value, joined by '=': $flag=$(release_age_flag_example "$flag")" >&2
                return 1 ;;
            --minimum-release-age=*|--jvm-minimum-release-age=*)
                if ! seconds=$(release_age_seconds_of "$value"); then
                    echo "Invalid ${flag%%=*} '$value': use a whole number with a unit (7d, 36h or 90m) of at most $(( release_age_most_seconds / 86400 ))d, or 0 for none" >&2
                    return 1
                fi
                if [ "${flag%%=*}" = --minimum-release-age ]; then
                    [ -z "$minimum_given" ] || { echo "--minimum-release-age is given twice ('$minimum_given', '$value'); give it once" >&2; return 1; }
                    minimum_given="$value"
                    release_age_flag_minimum_seconds="$seconds"
                else
                    [ -z "$jvm_minimum_given" ] || { echo "--jvm-minimum-release-age is given twice ('$jvm_minimum_given', '$value'); give it once" >&2; return 1; }
                    jvm_minimum_given="$value"
                    release_age_flag_jvm_minimum_seconds="$seconds"
                fi ;;
            --skip-release-age-for=*)
                if [ -z "$value" ] || [[ "$value" == ,* || "$value" == *, || "$value" == *,,* ]]; then
                    echo "--skip-release-age-for has an empty name in '$value': give names separated by commas, as in --skip-release-age-for=gradle,jdk" >&2
                    return 1
                fi
                names="${names:+$names,}$value" ;;
            *)
                echo "Unknown flag '$flag' (supported: $supported_text)" >&2
                return 1 ;;
        esac
    done
    [ -n "$names" ] || return 0
    if [ "$release_age_flag_minimum_seconds" -eq 0 ] && [ "$release_age_flag_jvm_minimum_seconds" -eq 0 ]; then
        echo "--skip-release-age-for needs a minimum release age ($(release_age_flags_text " or " $(printf '%s\n' $supported | grep -- '-minimum-release-age$'))): with none, nothing is held back" >&2
        return 1
    fi
    release_age_flag_names=$(printf '%s\n' "$names" | tr ',' '\n' | LC_ALL=C sort -u | paste -sd, -)
}

# The given flags as a command's help names them, joined by the separator given first.
release_age_flags_text() {
    local separator="$1" flag text=""
    shift

    for flag in "$@"; do
        case "$flag" in
            --no-cache) text+="${text:+$separator}$flag" ;;
            --skip-release-age-for) text+="${text:+$separator}$flag=<name>[,<name>…]" ;;
            *) text+="${text:+$separator}$flag=<duration>" ;;
        esac
    done
    printf '%s\n' "$text"
}

release_age_flag_example() {
    case "$1" in
        --skip-release-age-for) printf 'gradle\n' ;;
        *) printf '7d\n' ;;
    esac
}

# Each name in release_age_flag_names that isn't among the known names given on stdin, one per line; nothing when every name is known.
release_age_unknown_names() {
    local known

    known=$(cat)
    printf '%s\n' "$release_age_flag_names" | tr ',' '\n' | while IFS= read -r name; do
        [ -n "$name" ] || continue
        printf '%s\n' "$known" | grep -Fxq -- "$name" || printf '%s\n' "$name"
    done
}
