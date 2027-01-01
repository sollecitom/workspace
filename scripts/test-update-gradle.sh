#!/usr/bin/env bash
# Checks the repos' update-gradle.sh against the live release list, with a stub gradlew that only records the version it
# is asked for, and PATH shims standing in for a failing curl and for GNU date, with and without a minimum release age (the
# workspace's release-age.sh, copied where the script looks for it). Every repo's copy must be identical.
# Usage: test-update-gradle.sh [path to update-gradle.sh] (default: swissknife's)
set -uo pipefail
shopt -s nullglob

workspace_root=$(cd "$(dirname "$0")/.." && pwd)
script="${1:-$workspace_root/swissknife/scripts/update-gradle.sh}"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
real_curl=$(command -v curl)
failures=0

fail() { echo "FAILED: $1" >&2; failures=$(( failures + 1 )); }

[ -f "$script" ] || { echo "No update-gradle.sh at $script; pass its path as the first argument." >&2; exit 2; }
# facts is unwired from the workspace flows, so its copy is left as it is.
copies=()
for copy in "$workspace_root"/*/scripts/update-gradle.sh; do
    [ "$copy" = "$workspace_root/facts/scripts/update-gradle.sh" ] || copies+=("$copy")
done
[ "${#copies[@]}" -gt 0 ] || fail "no repo copies of update-gradle.sh under $workspace_root to compare"
for copy in "${copies[@]}"; do
    cmp -s "$copy" "$script" || fail "$copy differs from $script"
done

# A repo on wrapper version $1, with a stub gradlew, an empty shim directory and the workspace's release-age helper beside it.
fresh() {
    rm -rf "$sandbox/repo" "$sandbox/shims" "$sandbox/scripts" && mkdir -p "$sandbox/repo/gradle/wrapper" "$sandbox/shims" "$sandbox/scripts"
    cp "$workspace_root/scripts/release-age.sh" "$sandbox/scripts/"
    printf 'distributionUrl=https\\://services.gradle.org/distributions/gradle-%s-all.zip\n' "$1" > "$sandbox/repo/gradle/wrapper/gradle-wrapper.properties"
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/repo/gradlew.calls"\n' "$sandbox" > "$sandbox/repo/gradlew"
    chmod +x "$sandbox/repo/gradlew"
}

shim() {
    printf '#!/usr/bin/env bash\n%s\n' "$2" > "$sandbox/shims/$1"
    chmod +x "$sandbox/shims/$1"
}

# Runs the script with the minimum release age in $age (seconds, none when empty) and the names in $skip, as the workspace
# update sets them; sets exit_code, output and requested (the version gradlew was asked for, or "none").
age=""
skip=""
week=$(( 7 * 24 * 60 * 60 ))
run() {
    rm -f "$sandbox/repo/gradlew.calls"
    output=$( cd "$sandbox/repo" && PATH="$sandbox/shims:$PATH" WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS="$age" WORKSPACE_SKIP_RELEASE_AGE_FOR="$skip" bash "$script" 2>&1 )
    exit_code=$?
    requested=$(sed -nE 's/.*--gradle-version ([^ ]+).*/\1/p' "$sandbox/repo/gradlew.calls" 2>/dev/null)
    requested="${requested:-none}"
}

is_higher() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]; }

# With no minimum release age, the highest final release is adopted without its publication time being looked up, and the
# script needs nothing from the workspace.
fresh 9.9.2; rm -r "$sandbox/scripts"; shim curl "case \"\$*\" in *-fsSIL*) exit 22 ;; esac; exec $real_curl \"\$@\""; run
[ "$exit_code" -eq 0 ] && is_higher "$requested" 9.9.2 || fail "no minimum age adopts the highest release: exit $exit_code, asked for $requested: $output"
case "$output" in *"Holding back"*) fail "no minimum age holds nothing back: $output" ;; esac

# A minimum release age without the workspace's helper fails, saying so, before the wrapper task.
fresh 9.9.2; rm -r "$sandbox/scripts"; age=$week; run
[ "$exit_code" -ne 0 ] && [ "$requested" = none ] || fail "a minimum age without the helper fails: exit $exit_code, asked for $requested"
case "$output" in *"A minimum release age needs the workspace's ../scripts/release-age.sh, which isn't there"*) ;; *) fail "a missing helper is named: $output" ;; esac

# A minimum release age that isn't in seconds fails, naming its variable.
fresh 9.9.2; age=7d; run; age=$week
[ "$exit_code" -ne 0 ] && [ "$requested" = none ] || fail "a minimum age that isn't in seconds fails: exit $exit_code, asked for $requested"

# Under a seven-day minimum release age, an old enough release higher than the current one is adopted.
fresh 9.9.2; run
[ "$exit_code" -eq 0 ] && is_higher "$requested" 9.9.2 || fail "adopting a release with this machine's date: exit $exit_code, asked for $requested"

# The same with GNU date, where the machine has it.
gnu_date=$(command -v gdate || true)
if [ -n "$gnu_date" ]; then
    fresh 9.9.2; shim date "exec $gnu_date \"\$@\""; run
    [ "$exit_code" -eq 0 ] && is_higher "$requested" 9.9.2 || fail "adopting a release with GNU date: exit $exit_code, asked for $requested"
else
    echo "Skipped the GNU date case: no gdate on PATH"
fi

# A release list that can't be fetched fails the run before the wrapper task.
fresh 9.9.2; shim curl "case \"\$*\" in *versions/all*) exit 22 ;; esac; exec $real_curl \"\$@\""; run
[ "$exit_code" -ne 0 ] && [ "$requested" = none ] || fail "an unfetchable release list: exit $exit_code, asked for $requested"

# A release list that isn't JSON fails the run too.
fresh 9.9.2; shim curl "case \"\$*\" in *versions/all*) echo garbage; exit 0 ;; esac; exec $real_curl \"\$@\""; run
[ "$exit_code" -ne 0 ] && [ "$requested" = none ] || fail "a release list that isn't JSON: exit $exit_code, asked for $requested"

# A distribution whose publication time isn't readable is held back, so the current version stays, and --skip-release-age-for=gradle takes it now.
fresh 9.9.2; shim curl "case \"\$*\" in *-fsSIL*) printf 'HTTP/2 200\r\nlast-modified: someday\r\n'; exit 0 ;; esac; exec $real_curl \"\$@\""; run
[ "$exit_code" -eq 0 ] && [ "$requested" = 9.9.2 ] || fail "an unreadable publication time: exit $exit_code, asked for $requested"
case "$output" in *"Holding back Gradle: not upgrading to "*" (currently 9.9.2): its age is unknown (its distribution has no readable publication time), so its 7d minimum release age can't be checked; to take it now, add --skip-release-age-for=gradle"*) ;; *) fail "an unreadable publication time names the release held back: $output" ;; esac
skip=gradle; run; skip=""
[ "$exit_code" -eq 0 ] && is_higher "$requested" 9.9.2 || fail "the name takes a release of unknown age: exit $exit_code, asked for $requested"
case "$output" in *"Allowing Gradle $requested before its minimum release age: --skip-release-age-for=gradle"*) ;; *) fail "the release the name takes is reported: $output" ;; esac

# A release published just now is held back, saying until when, with the version it isn't replacing and how to take it now, and the name takes it.
fresh 9.9.2; shim curl "case \"\$*\" in *-fsSIL*) printf 'HTTP/2 200\r\nlast-modified: %s\r\n' \"\$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S GMT')\"; exit 0 ;; esac; exec $real_curl \"\$@\""; run
[ "$exit_code" -eq 0 ] && [ "$requested" = 9.9.2 ] || fail "a young release: exit $exit_code, asked for $requested"
printf '%s\n' "$output" | grep -Eq '^Holding back Gradle: not upgrading to [^ ]+ \(currently 9\.9\.2\) until [0-9-]{10} [0-9:]{5} UTC \(published [0-9-]{10} [0-9:]{5} UTC; minimum release age 7d\); to take it now, add --skip-release-age-for=gradle$' \
    || fail "a young release names the release held back: $output"
skip=gradle; run; skip=""
[ "$exit_code" -eq 0 ] && is_higher "$requested" 9.9.2 || fail "the name takes a young release: exit $exit_code, asked for $requested"
case "$output" in *"Holding back"*) fail "the name holds nothing back: $output" ;; esac
# The name lifts the age only: a release it takes whose checksum can't be fetched still fails the run before the wrapper task.
fresh 9.9.2; shim curl "case \"\$*\" in *-fsSIL*) printf 'HTTP/2 200\r\nlast-modified: %s\r\n' \"\$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S GMT')\"; exit 0 ;; *.sha256*) exit 22 ;; esac; exec $real_curl \"\$@\""
skip=gradle; run; skip=""
[ "$exit_code" -ne 0 ] && [ "$requested" = none ] || fail "a named release whose checksum can't be fetched fails: exit $exit_code, asked for $requested"
case "$output" in *"Failed to fetch the checksum of "*) ;; *) fail "a checksum that can't be fetched is named: $output" ;; esac
age=""

# Inside the workspace pipeline, the version update's problems report is kept before the wrapper task overwrites it.
fresh 9.9.2
mkdir -p "$sandbox/kept" "$sandbox/repo/build/reports/problems"
cp "$workspace_root/scripts/build-warnings.sh" "$sandbox/scripts/"
WORKSPACE_PROBLEMS_REPORTS_DIR="$sandbox/kept" bash "$sandbox/scripts/build-warnings.sh" start
echo '<html>version update problems</html>' > "$sandbox/repo/build/reports/problems/problems-report.html"
export WORKSPACE_PROBLEMS_REPORTS_DIR="$sandbox/kept"
run
unset WORKSPACE_PROBLEMS_REPORTS_DIR
[ "$exit_code" -eq 0 ] && [ -f "$sandbox/kept/kept-reports.tsv" ] && [ "$(wc -l < "$sandbox/kept/kept-reports.tsv")" -eq 1 ] \
    || fail "the version update's problems report kept before the wrapper task: exit $exit_code"
rm -rf "$sandbox/scripts" "$sandbox/kept"

if [ "$failures" -gt 0 ]; then
    echo "update-gradle.sh: $failures check(s) failed" >&2
    exit 1
fi
echo "update-gradle.sh: all checks passed"
