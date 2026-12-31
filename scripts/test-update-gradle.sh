#!/usr/bin/env bash
# Checks the repos' update-gradle.sh against the live release list, with a stub gradlew that only records the version it
# is asked for, and PATH shims standing in for a failing curl and for GNU date. Every repo's copy must be identical.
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

# A repo on wrapper version $1, with a stub gradlew and an empty shim directory.
fresh() {
    rm -rf "$sandbox/repo" "$sandbox/shims" && mkdir -p "$sandbox/repo/gradle/wrapper" "$sandbox/shims"
    printf 'distributionUrl=https\\://services.gradle.org/distributions/gradle-%s-all.zip\n' "$1" > "$sandbox/repo/gradle/wrapper/gradle-wrapper.properties"
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/repo/gradlew.calls"\n' "$sandbox" > "$sandbox/repo/gradlew"
    chmod +x "$sandbox/repo/gradlew"
}

shim() {
    printf '#!/usr/bin/env bash\n%s\n' "$2" > "$sandbox/shims/$1"
    chmod +x "$sandbox/shims/$1"
}

# Runs the script; sets exit_code, output and requested (the version gradlew was asked for, or "none").
run() {
    output=$( cd "$sandbox/repo" && PATH="$sandbox/shims:$PATH" bash "$script" 2>&1 )
    exit_code=$?
    requested=$(sed -nE 's/.*--gradle-version ([^ ]+).*/\1/p' "$sandbox/repo/gradlew.calls" 2>/dev/null)
    requested="${requested:-none}"
}

is_higher() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]; }

# An old enough release higher than the current one is adopted.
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

# A distribution whose publication time isn't readable is held back, so the current version stays.
fresh 9.9.2; shim curl "case \"\$*\" in *-fsSIL*) printf 'HTTP/2 200\r\nlast-modified: someday\r\n'; exit 0 ;; esac; exec $real_curl \"\$@\""; run
[ "$exit_code" -eq 0 ] && [ "$requested" = 9.9.2 ] || fail "an unreadable publication time: exit $exit_code, asked for $requested"
case "$output" in *"Holding back Gradle"*"no readable publication time"*) ;; *) fail "an unreadable publication time names the release held back" ;; esac

# Inside the workspace pipeline, the version update's problems report is kept before the wrapper task overwrites it.
fresh 9.9.2
mkdir -p "$sandbox/scripts" "$sandbox/kept" "$sandbox/repo/build/reports/problems"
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
