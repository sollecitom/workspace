#!/usr/bin/env bash
# Checks release-age.sh: the durations the flags take, how durations and times are written, the names taken now, the flags of each command, and the time left
# the update summary shows.
set -uo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
source "$scripts/release-age.sh"
failures=0
fail() { echo "FAILED: $1" >&2; failures=$(( failures + 1 )); }
day=$(( 24 * 60 * 60 ))

# A duration is a whole number with a unit, or 0.
[ "$(release_age_seconds_of 7d)" = 604800 ] && [ "$(release_age_seconds_of 36h)" = 129600 ] && [ "$(release_age_seconds_of 90m)" = 5400 ] \
    && [ "$(release_age_seconds_of 0)" = 0 ] && [ "$(release_age_seconds_of 08d)" = 691200 ] || fail "durations read as whole seconds"
for text in 7 7D 1.5d -1d 7d12h d '' 1234567d ' 7d'; do
    if release_age_seconds_of "$text" >/dev/null; then fail "'$text' isn't a duration"; fi
done

# A duration is written as at most two units, rounded up at the smallest shown, a trailing zero unit dropped.
[ "$(release_age_duration_text $(( 4 * day + 20 * 3600 + 30 * 60 )))" = "4d 21h" ] || fail "4d 20h 30m reads 4d 21h"
[ "$(release_age_duration_text $(( 23 * 3600 + 59 * 60 + 30 )))" = "1d" ] || fail "23h 59m 30s reads 1d"
[ "$(release_age_duration_text 30)" = "1m" ] || fail "30s reads 1m"
[ "$(release_age_duration_text $(( 5 * 3600 + 10 * 60 )))" = "5h 10m" ] || fail "5h 10m reads as it is"
[ "$(release_age_duration_text $(( 6 * day )))" = "6d" ] && [ "$(release_age_duration_text 10800)" = "3h" ] && [ "$(release_age_duration_text 720)" = "12m" ] \
    || fail "a trailing zero unit is dropped"
[ "$(release_age_duration_text 129600)" = "1d 12h" ] && [ "$(release_age_duration_text 604800)" = "7d" ] || fail "an age reads in the same units"

# Times are UTC to the minute; the time a release becomes adoptable is rounded up, never shown early.
[ "$(release_age_utc_time 1798797659)" = "2027-01-01 10:00 UTC" ] || fail "a time is written down to the minute: $(release_age_utc_time 1798797659)"
[ "$(release_age_until_time 1798797601)" = "2027-01-01 10:01 UTC" ] && [ "$(release_age_until_time 1798797600)" = "2027-01-01 10:00 UTC" ] \
    || fail "the time a release becomes adoptable is rounded up to the minute"
[ "$(release_age_epoch_of "2027-01-01 10:00 UTC")" = 1798797600 ] || fail "a written time reads back"

# The variables the entry point sets: none by default, digits only.
[ "$(WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS='' release_age_minimum_seconds)" = 0 ] && [ "$(WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=604800 release_age_jvm_minimum_seconds)" = 604800 ] \
    || fail "the minimum ages read from their variables"
refusal=$(WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS=7d release_age_minimum_seconds 2>&1) && fail "a minimum age that isn't whole seconds is refused"
case "$refusal" in *"WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS must be a whole number of seconds, not '7d'"*) ;; *) fail "the refusal names the variable: $refusal" ;; esac

# A name is matched exactly, among the names given.
WORKSPACE_SKIP_RELEASE_AGE_FOR="gradle,org.example:library" release_age_skipped_for org.example:library || fail "a name given is taken now"
if WORKSPACE_SKIP_RELEASE_AGE_FOR="gradle,org.example:library" release_age_skipped_for org.example; then fail "a name matches only in full"; fi
if WORKSPACE_SKIP_RELEASE_AGE_FOR="org.example:*" release_age_skipped_for org.example:library; then fail "a name holds no wildcard"; fi
if WORKSPACE_SKIP_RELEASE_AGE_FOR="" release_age_skipped_for gradle; then fail "no names take nothing"; fi

# The lines about a release's age.
[ "$(release_age_held_clause pushed 1798797600 604800 pulsar)" = "until 2027-01-08 10:00 UTC (pushed 2027-01-01 10:00 UTC; minimum release age 7d); to take it now, add --skip-release-age-for=pulsar" ] \
    || fail "a held clause: $(release_age_held_clause pushed 1798797600 604800 pulsar)"
[ "$(release_age_unknown_clause "no push time" 129600 pulsar)" = "its age is unknown (no push time), so its 1d 12h minimum release age can't be checked; to take it now, add --skip-release-age-for=pulsar" ] \
    || fail "an unknown clause: $(release_age_unknown_clause "no push time" 129600 pulsar)"
[ "$(release_age_allowing_line "Gradle 9.10.0" gradle)" = "Allowing Gradle 9.10.0 before its minimum release age: --skip-release-age-for=gradle" ] || fail "an allowing line"

# The summary shows the time left before a held release becomes adoptable, worked out when it prints; a time already past says so; other lines stay.
until=$(release_age_until_time $(( $(date -u +%s) + 4 * day + 20 * 3600 + 30 * 60 )))
[ "$(release_age_with_time_left "Holding back Gradle: not upgrading to 9.10.0 (currently 9.9.4) until $until (published x; minimum release age 7d); to take it now, add --skip-release-age-for=gradle")" \
    = "Holding back Gradle: not upgrading to 9.10.0 (currently 9.9.4) for 4d 21h more, until $until (published x; minimum release age 7d); to take it now, add --skip-release-age-for=gradle" ] \
    || fail "the time left goes before the time a release becomes adoptable: $(release_age_with_time_left "Holding back Gradle until $until (x)")"
[ "$(release_age_with_time_left "Holding back Gradle until 2000-01-01 10:00 UTC (x)")" = "Holding back Gradle until 2000-01-01 10:00 UTC (already past) (x)" ] || fail "a time already past says so"
later=$(release_age_until_time $(( $(date -u +%s) + 6 * day + 30 * 60 )))
[ "$(release_age_with_time_left "Holding back JDK 27: its first GA build, jdk-27+35, is too young: until $until (x); svc1 has no example/java:27-jre-x digest it may pin until $later (y); to take it now, add --skip-release-age-for=jdk,example/java")" \
    = "Holding back JDK 27: its first GA build, jdk-27+35, is too young: for 4d 21h more, until $until (x); svc1 has no example/java:27-jre-x digest it may pin for 6d 1h more, until $later (y); to take it now, add --skip-release-age-for=jdk,example/java" ] \
    || fail "a line held for two reasons shows the time left for each: $(release_age_with_time_left "a until $until b until $later c")"
[ "$(release_age_with_time_left "Holding back JDK 28: Gradle 9.9.4 lists Java up to 27")" = "Holding back JDK 28: Gradle 9.9.4 lists Java up to 27" ] || fail "a line with no time stays as it is"

# Flags: any order, combined, each value once; a refusal says why and names what the command takes.
all="--no-cache --minimum-release-age --jvm-minimum-release-age --skip-release-age-for"
parse() { release_age_parse_flags "$@" 2>&1; }
release_age_parse_flags "$all" || fail "no flags parse"
[ "$release_age_flag_no_cache$release_age_flag_minimum_seconds$release_age_flag_jvm_minimum_seconds$release_age_flag_names" = "000" ] || fail "no flags means nothing set"
release_age_parse_flags "$all" --skip-release-age-for=pulsar,gradle --minimum-release-age=36h --no-cache --skip-release-age-for=jdk,gradle --jvm-minimum-release-age=7d \
    || fail "every flag together parses"
[ "$release_age_flag_no_cache $release_age_flag_minimum_seconds $release_age_flag_jvm_minimum_seconds $release_age_flag_names" = "1 129600 604800 gradle,jdk,pulsar" ] \
    || fail "flags in any order set everything, the names combined, sorted and once each: $release_age_flag_no_cache $release_age_flag_minimum_seconds $release_age_flag_jvm_minimum_seconds $release_age_flag_names"
release_age_parse_flags "$all" --jvm-minimum-release-age=7d --skip-release-age-for=jdk || fail "names need any minimum age, the JVM one included"
refused() {
    local expected="$1" output
    shift
    if output=$(parse "$@"); then fail "refused: $*"; return; fi
    case "$output" in *"$expected"*) ;; *) fail "refusing '$*' says: $expected; it said: $output" ;; esac
}
refused "Unknown flag '--fast' (supported: --no-cache, --minimum-release-age=<duration>, --jvm-minimum-release-age=<duration>, --skip-release-age-for=<name>[,<name>…])" "$all" --fast
refused "Unknown flag '--skip-jvm-release-age'" "$all" --skip-jvm-release-age
refused "Unknown flag '--no-cache=1'" "$all" --no-cache=1
refused "Invalid --minimum-release-age '7': use a whole number with a unit (7d, 36h or 90m) of at most 115740d, or 0 for none" "$all" --minimum-release-age=7
# A duration longer than the variables' ten digits of seconds is refused here, not by the update step reading it.
release_age_parse_flags "$all" --minimum-release-age=115740d --jvm-minimum-release-age=166666666m || fail "the longest durations parse"
[ "$release_age_flag_minimum_seconds $release_age_flag_jvm_minimum_seconds" = "9999936000 9999999960" ] || fail "the longest durations read as their seconds"
refused "Invalid --minimum-release-age '115741d'" "$all" --minimum-release-age=115741d
refused "Invalid --jvm-minimum-release-age '166666667m'" "$all" --jvm-minimum-release-age=166666667m
refused "Invalid --minimum-release-age '9999999999d'" "$all" --minimum-release-age=9999999999d
refused "Invalid --jvm-minimum-release-age ''" "$all" --jvm-minimum-release-age=
refused "--minimum-release-age needs a value, joined by '=': --minimum-release-age=7d" "$all" --minimum-release-age 7d
refused "--minimum-release-age is given twice ('7d', '7d'); give it once" "$all" --minimum-release-age=7d --minimum-release-age=7d
refused "--jvm-minimum-release-age is given twice ('7d', '3d'); give it once" "$all" --jvm-minimum-release-age=7d --jvm-minimum-release-age=3d
refused "--skip-release-age-for needs a minimum release age (--minimum-release-age=<duration> or --jvm-minimum-release-age=<duration>): with none, nothing is held back" \
    "$all" --skip-release-age-for=gradle
refused "--skip-release-age-for needs a minimum release age" "$all" --minimum-release-age=0 --skip-release-age-for=gradle
refused "--skip-release-age-for has an empty name in ''" "$all" --minimum-release-age=7d --skip-release-age-for=
refused "--skip-release-age-for has an empty name in 'a,,b'" "$all" --minimum-release-age=7d --skip-release-age-for=a,,b
refused "--skip-release-age-for has an empty name in 'a,'" "$all" --minimum-release-age=7d --skip-release-age-for=a,
# A command taking fewer flags names only those, and only the ages it takes lift the need for one.
refused "Unknown flag '--minimum-release-age=7d' (supported: --jvm-minimum-release-age=<duration>, --skip-release-age-for=<name>[,<name>…])" \
    "--jvm-minimum-release-age --skip-release-age-for" --minimum-release-age=7d
refused "--skip-release-age-for needs a minimum release age (--jvm-minimum-release-age=<duration>)" "--jvm-minimum-release-age --skip-release-age-for" --skip-release-age-for=jdk

# The names not among those known.
release_age_parse_flags "$all" --minimum-release-age=7d --skip-release-age-for=gradle,org.example:libary,pulsar
[ "$(printf '%s\n' gradle pulsar org.example:library | release_age_unknown_names)" = "org.example:libary" ] || fail "an unknown name is found"

if [ "$failures" -gt 0 ]; then
    echo "release-age.sh: $failures check(s) failed" >&2
    exit 1
fi
echo "release-age.sh: all checks passed"
