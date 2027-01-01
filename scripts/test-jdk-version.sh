#!/usr/bin/env bash
# Checks how an update picks the JDK version to move to, with Adoptium and the services' image checks stubbed and Gradle's compatibility page as it ships.
set -uo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
failures=0
fail() { echo "FAILED: $1" >&2; failures=$(( failures + 1 )); }

workspace_root="$sandbox/workspace"
mkdir -p "$workspace_root/policy"
export GRADLE_USER_HOME="$sandbox/gradle-home"
source "$scripts/jdk-version.sh"
day=$(( 24 * 60 * 60 ))
now=$(date -u +%s)

# The Java Compatibility table of Gradle 9.9.4's compatibility page, copied as it ships, with the text around it.
compatibility_page_9_9_4() {
    cat <<'PAGE'
<a id="java_runtime"></a>
## Java Runtime

See the table below for the Java version supported by a specific Gradle release:

<a id="java-compatibility-table"></a>
**Java Compatibility**

| Java version | Support for toolchains | Support for running Gradle |
| --- | --- | --- |
| 8 | N/A | 2.0 to 8.14.x |
| 9 | N/A | 4.3 to 8.14.x |
| 10 | N/A | 4.7 to 8.14.x |
| 11 | N/A | 5.0 to 8.14.x |
| 12 | N/A | 5.4 to 8.14.x |
| 13 | N/A | 6.0 to 8.14.x |
| 14 | N/A | 6.3 to 8.14.x |
| 15 | 6.7 | 6.7 to 8.14.x |
| 16 | 7.0 | 7.0 to 8.14.x |
| 17 | 7.3 | 7.3 and after |
| 18 | 7.5 | 7.5 and after |
| 19 | 7.6 | 7.6 and after |
| 20 | 8.1 | 8.3 and after |
| 21 | 8.4 | 8.5 and after |
| 22 | 8.7 | 8.8 and after |
| 23 | 8.10 | 8.10 and after |
| 24 | 8.14 | 8.14 and after |
| 25 | 9.1.0 | 9.1.0 and after |
| 26 | 9.4.0 | 9.4.0 and after |
| 27 | 9.8.0 | 9.8.0 and after |

> **Note**
>
> We only list versions in the table above once we have tested that they work without any warnings.

**Embedded Kotlin version**

| Embedded Kotlin version | Minimum Gradle version | Kotlin Language version |
| --- | --- | --- |
| 2.4.0 | 99.0 | 2.4 |
PAGE
}

# A downloaded -all distribution of the given Gradle version, holding the given compatibility page.
distribution() {
    local version="$1"
    local page="$2"
    local folder="$GRADLE_USER_HOME/wrapper/dists/gradle-$version-all/abc123/gradle-$version/docs/userguide"

    mkdir -p "$folder" && printf '%s\n' "$page" > "$folder/compatibility.md"
}

# Listed repos whose wrappers download the given Gradle versions, each naming JDK 25.
repos() {
    local repo=0 version

    rm -rf "$workspace_root"/repo*
    for version in "$@"; do
        repo=$(( repo + 1 ))
        mkdir -p "$workspace_root/repo$repo/gradle/wrapper"
        printf 'distributionUrl=https\\://services.gradle.org/distributions/gradle-%s-all.zip\n' "$version" > "$workspace_root/repo$repo/gradle/wrapper/gradle-wrapper.properties"
        printf 'toolchainVendor=ADOPTIUM\ntoolchainVersion=25\n' > "$workspace_root/repo$repo/$daemon_jvm_properties_path"
    done
    modules="workspace $(cd "$workspace_root" && ls -d repo* | tr '\n' ' ')"
}

# The stubs: Adoptium's majors, each major's first GA build published this many days ago, and the services' image checks: a tag, and a digest it may pin.
available="28 27 26 25"
first_ga_age_days=100
image_hold_for=""
image_tag_hold_for=""
adoptium_available_majors() { printf '%s\n' $available; }
adoptium_jdk_builds() { printf 'jdk-%s+35 %s https://github.com/adoptium/temurin%s-binaries/releases/download/x/a.tar.gz https://github.com/adoptium/temurin%s-binaries/releases/download/x/a.tar.gz.sig\n' "$1" "$(( now - first_ga_age_days * day ))" "$1" "$1"; }
jdk_candidate_image_tag_hold() { if [ "$2" = "$image_tag_hold_for" ]; then echo "Docker Hub has no example:$2-jre image for $1"; fi; }
image_age_hold_for=""
jdk_candidate_image_hold() {
    if [ "$2" = "$image_hold_for" ]; then echo "$1 has no example:$2-jre digest it may pin yet"; fi
    if [ "$2" = "$image_age_hold_for" ]; then echo "$1 has no example:$2-jre digest it may pin until later (first carried lately; minimum release age 7d); to take it now, add --skip-release-age-for=example"; fi
}

# Picks the candidate from JDK 25, capturing it and the lines held back.
choose() {
    jdk_held_lines=""
    choose_jdk_candidate "$modules" 25 2>/dev/null
    chosen="$jdk_candidate"
}

distribution 9.9.4 "$(compatibility_page_9_9_4)"
repos 9.9.4 9.9.4

# The cap parser reads Gradle 9.9.4's table as it ships.
[ "$(gradle_java_cap 9.9.4)" = 27 ] || fail "Gradle 9.9.4's table caps Java at 27: $(gradle_java_cap 9.9.4)"

# The candidate is the highest major Adoptium has within Gradle's cap, and each major above it is held back, saying why.
choose
[ "$chosen" = 27 ] || fail "the candidate is the highest major within the cap: '$chosen'"
[ "$jdk_held_lines" = "Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle" ] || fail "a major above the cap is held back: $jdk_held_lines"

# With no JVM minimum release age, a major whose first GA build came out today moves, its age never looked at.
first_ga_age_days=0
available="27 25"
choose
[ "$chosen" = 27 ] || fail "with no JVM minimum age, a new major moves: '$chosen' ($jdk_held_lines)"

# Under a JVM minimum release age, a major whose first GA build is younger is held back, saying until when and how to take it now, and the next one down is
# the candidate.
export WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$(( 7 * day ))
first_ga_age_days=3
available="27 26 25"
choose
case "$jdk_held_lines" in "Holding back JDK 27: its first GA build, jdk-27+35, is too young: until "*) ;; *) fail "a young major is held back: $jdk_held_lines" ;; esac
case "$jdk_held_lines" in *"Holding back JDK 26: its first GA build, jdk-26+35, is too young"*) ;; *) fail "every young major is held back: $jdk_held_lines" ;; esac
[ "$(printf '%s\n' "$jdk_held_lines" | head -n 1)" = "Holding back JDK 27: its first GA build, jdk-27+35, is too young: until $(release_age_until_time $(( now - 3 * day + 7 * day ))) (published $(release_age_utc_time $(( now - 3 * day ))); minimum release age 7d); to take it now, add --skip-release-age-for=jdk" ] \
    || fail "a major held back for its age ends saying how to take it now: $jdk_held_lines"
[ -z "$chosen" ] || fail "no major old enough leaves no candidate: '$chosen'"

# A major held for its first GA build's age whose services' digests are young too is held for both, and the line names every flag that takes them now.
available="27 25"
image_age_hold_for=27
choose
[ "$jdk_held_lines" = "Holding back JDK 27: its first GA build, jdk-27+35, is too young: until $(release_age_until_time $(( now - 3 * day + 7 * day ))) (published $(release_age_utc_time $(( now - 3 * day ))); minimum release age 7d); repo1 has no example:27-jre digest it may pin until later (first carried lately; minimum release age 7d); repo2 has no example:27-jre digest it may pin until later (first carried lately; minimum release age 7d); to take it now, add --skip-release-age-for=jdk,example" ] \
    || fail "a young major with young digests names every flag that takes it: $jdk_held_lines"
image_age_hold_for=""
image_hold_for=27
choose
case "$jdk_held_lines" in *"is too young: until "*"; to take it now, add --skip-release-age-for=jdk") ;; *) fail "a digest hold of another kind adds no name: $jdk_held_lines" ;; esac
case "$jdk_held_lines" in *"pin yet"*) fail "a digest hold of another kind isn't listed as an age hold: $jdk_held_lines" ;; esac
image_age_hold_for=""
image_hold_for=""

# A major with no image tag for a service is held back for that, with no word of the name, which couldn't move it: the tag is checked before the age.
available="27 25"
image_tag_hold_for=27
allowed=$(jdk_held_lines=""; WORKSPACE_SKIP_RELEASE_AGE_FOR=jdk choose_jdk_candidate "$modules" 25 2>&1 >/dev/null)
choose
[ "$jdk_held_lines" = "Holding back JDK 27: Docker Hub has no example:27-jre image for repo1" ] || fail "a major with no image tag is held back for it, before its age: $jdk_held_lines"
case "$allowed" in *"Allowing"*) fail "a major with no image tag lets no build in early: $allowed" ;; esac
image_tag_hold_for=""
# Nor does a major a service has no digest for yet: the name lets a build in only once the major is the candidate.
image_hold_for=27
rm -f "$sandbox/summary-lines"
WORKSPACE_SKIP_RELEASE_AGE_FOR=jdk WORKSPACE_JDK_SUMMARY_LINES_FILE="$sandbox/summary-lines" choose
[ -z "$chosen" ] && [ ! -s "$sandbox/summary-lines" ] || fail "a major held back for its image reports no build let in early: '$chosen' $(cat "$sandbox/summary-lines" 2>/dev/null)"
image_hold_for=""

# An unexpired override of a young first GA build lets its major move; an expired one doesn't.
available="27 25"
printf 'jdk 27 jdk-27+35 2999-01-01 the owner moves now\n' > "$jdk_release_age_overrides_file"
choose
[ "$chosen" = 27 ] || fail "an override allows a young major: '$chosen' ($jdk_held_lines)"
printf 'jdk 27 jdk-27+35 2000-01-01 the owner moved then\n' > "$jdk_release_age_overrides_file"
choose
[ -z "$chosen" ] || fail "an expired override allows nothing: '$chosen'"
printf 'jdk 27 not-a-release 2999-01-01 reason\n' > "$jdk_release_age_overrides_file"
if choose_jdk_candidate "$modules" 25 2>/dev/null; then fail "a malformed override fails the run"; fi
rm "$jdk_release_age_overrides_file"

# --skip-release-age-for=jdk lets a young first GA build's major move, saying so, also through the file the update keeps its summary's JDK lines in, and lifts
# nothing but the age: Gradle's cap and a hold still hold their majors back, with no word of the name, which wouldn't help them.
available="28 27 25"
allowed=$(jdk_held_lines=""; WORKSPACE_SKIP_RELEASE_AGE_FOR=jdk WORKSPACE_JDK_SUMMARY_LINES_FILE="$sandbox/summary-lines" choose_jdk_candidate "$modules" 25 2>&1 >/dev/null)
WORKSPACE_SKIP_RELEASE_AGE_FOR=jdk choose
[ "$chosen" = 27 ] || fail "the name lets a young major move: '$chosen' ($jdk_held_lines)"
case "$allowed" in *"Allowing JDK build jdk-27+35 before its minimum release age: --skip-release-age-for=jdk"*) ;; *) fail "a major the name lets move is reported: $allowed" ;; esac
grep -qx 'Allowing JDK build jdk-27+35 before its minimum release age: --skip-release-age-for=jdk' "$sandbox/summary-lines" || fail "a major the name lets move reaches the update summary"
[ "$jdk_held_lines" = "Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle" ] || fail "the name doesn't lift Gradle's cap: $jdk_held_lines"
printf 'jdk 27 2999-01-01 Jib fails on 27\n' > "$jdk_holds_file"
WORKSPACE_SKIP_RELEASE_AGE_FOR=jdk choose
[ -z "$chosen" ] || fail "the name doesn't lift a hold: '$chosen'"
case "$jdk_held_lines" in *"Holding back JDK 27: held until 2999-01-01 (Jib fails on 27) in "*) ;; *) fail "a major held with the name names the hold: $jdk_held_lines" ;; esac
case "$jdk_held_lines" in *"to take it now"*) fail "a line held back for anything but the age doesn't suggest the name: $jdk_held_lines" ;; esac
rm "$jdk_holds_file"
printf 'jdk 27 not-a-release 2999-01-01 reason\n' > "$jdk_release_age_overrides_file"
if WORKSPACE_SKIP_RELEASE_AGE_FOR=jdk choose_jdk_candidate "$modules" 25 2>/dev/null; then fail "a malformed override fails the run with the name too"; fi
rm "$jdk_release_age_overrides_file"
WORKSPACE_SKIP_RELEASE_AGE_FOR=eclipse-temurin,gradle choose
[ -z "$chosen" ] || fail "only the name jdk lifts a JDK build's age: '$chosen'"
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=7d choose_jdk_candidate "$modules" 25 2>/dev/null && fail "a JVM minimum age that isn't whole seconds fails the run"
first_ga_age_days=100

# A malformed jdk line in either policy file fails the run before anything is picked, whichever major it names, even when no newer major is looked at.
available="25"
printf 'jdk 31 2999-01-01\n' > "$jdk_holds_file"
if choose_jdk_candidate "$modules" 25 2>/dev/null; then fail "a malformed hold on a major never considered fails the run"; fi
rm "$jdk_holds_file"
printf 'jdk 31 jdk-30.0.1+1 2999-01-01 a release of another major\n' > "$jdk_release_age_overrides_file"
if choose_jdk_candidate "$modules" 25 2>/dev/null; then fail "a malformed override on a major never considered fails the run"; fi
rm "$jdk_release_age_overrides_file"
available="27 25"

# A held major is held back, naming the hold; an expired hold is reported and the major moves; a malformed hold fails the run.
printf 'jdk 27 2999-01-01 Jib fails on 27\n' > "$jdk_holds_file"
choose
case "$jdk_held_lines" in "Holding back JDK 27: held until 2999-01-01 (Jib fails on 27) in "*) ;; *) fail "a held major is held back: $jdk_held_lines" ;; esac
printf 'jdk 27 2000-01-01 Jib failed on 27\n' > "$jdk_holds_file"
expired=$(jdk_held_lines=""; choose_jdk_candidate "$modules" 25 2>&1 >/dev/null)
choose
[ "$chosen" = 27 ] || fail "an expired hold doesn't hold: '$chosen'"
case "$expired" in *"Hold on JDK 27 expired on 2000-01-01"*) ;; *) fail "an expired hold is reported: $expired" ;; esac
printf 'jdk 27 someday\n' > "$jdk_holds_file"
if choose_jdk_candidate "$modules" 25 2>/dev/null; then fail "a malformed jdk hold fails the run"; fi
printf 'brew temurin 27 2999-01-01 the shell stays on 26\n' > "$jdk_holds_file"
choose
[ "$chosen" = 27 ] || fail "a brew hold doesn't hold the JDK version: '$chosen'"
rm "$jdk_holds_file"

# A service with no digest it may pin for a major holds that major back, naming the service.
image_hold_for=27
choose
[ "$jdk_held_lines" = "Holding back JDK 27: repo1 has no example:27-jre digest it may pin yet" ] || fail "a service with no digest holds the major back: $jdk_held_lines"
image_hold_for=""

# A cap that can't be read holds every newer major back: the lowest Gradle version's distribution is missing.
available="27 25"
repos 9.9.4 9.7.0
choose
[ -z "$chosen" ] || fail "a missing distribution leaves no candidate: '$chosen'"
[ "$jdk_held_lines" = "Holding back JDK 27: the distribution of Gradle 9.7.0 isn't downloaded, so its Java compatibility table can't be read" ] || fail "a missing distribution is the reason: $jdk_held_lines"

# With repos on different Gradle versions, the cap comes from the lowest one's table.
distribution 9.7.0 "$(compatibility_page_9_9_4 | sed '/^| 27 /d')"
available="28 27 26 25"
choose
[ "$chosen" = 26 ] || fail "the cap comes from the lowest Gradle version: '$chosen'"
case "$jdk_held_lines" in *"Holding back JDK 27: Gradle 9.7.0 lists Java up to 26 for running Gradle"*) ;; *) fail "the lowest Gradle version names the cap: $jdk_held_lines" ;; esac

# A table in which no row qualifies holds the candidate back.
distribution 9.7.0 "$(compatibility_page_9_9_4 | sed 's/ and after |/ to 9.9.x |/')"
choose
[ -z "$chosen" ] || fail "a table with no qualifying row leaves no candidate: '$chosen'"
case "$jdk_held_lines" in *"Holding back JDK 27: Gradle 9.7.0's Java compatibility table lists no Java version for running Gradle that this check can read"*) ;; *) fail "a table with no qualifying row is the reason: $jdk_held_lines" ;; esac

# A row whose “X and after” names a Gradle version later than the distribution's own doesn't count, and nor does a “… to 8.14.x” row.
[ "$(compatibility_page_9_9_4 | sed 's/^| 27 | 9.8.0 | 9.8.0 and after |/| 27 | 9.8.0 | 9.10.0 and after |/' | java_cap_from_compatibility_table 9.9.4)" = 26 ] || fail "a row for a later Gradle version doesn't count"
[ "$(compatibility_page_9_9_4 | awk '/^\| 1[0-9] |^\| 2[0-9] /{ next } { print }' | java_cap_from_compatibility_table 9.9.4)" = "" ] || fail "rows reading “to 8.14.x” don't count"
[ "$(compatibility_page_9_9_4 | java_cap_from_compatibility_table 9.8.0)" = 27 ] || fail "a row whose Gradle version is the distribution's own counts"

if [ "$failures" -gt 0 ]; then
    echo "jdk-version.sh: $failures check(s) failed" >&2
    exit 1
fi
echo "jdk-version.sh: all checks passed"
