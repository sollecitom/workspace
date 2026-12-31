#!/usr/bin/env bash
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
source <(sed -n '/^print_summary_box()/,/^}/p; /^build_warnings()/,/^}/p; /^print_warning_lines()/,/^}/p; /^print_warnings_summary()/,/^}/p' "$scripts/workspace.sh")
start_dir="$scripts/.."
pipeline_problems_reports_dir="$sandbox/kept"
mkdir "$pipeline_problems_reports_dir"

# A problems report as Gradle writes it: the diagnostics are JSON inside the HTML.
write_problems_report() {
    local repo="$1"
    local diagnostics="$2"
    mkdir -p "$sandbox/$repo/build/reports/problems"
    printf '<html><script type="application/json" id="diagnostics">\n[%s]\n</script>\n<script type="application/json" id="problems-summary">{}</script></html>\n' \
        "$diagnostics" > "$sandbox/$repo/build/reports/problems/problems-report.html"
}

kotlin_warning() {
    local diagnostic="$1"
    local path="$2"
    local line="$3"
    local message="$4"
    local task="$5"
    printf '{"problemId":[{"name":"kotlin","displayName":"Kotlin"},{"name":"compiler:warning","displayName":"Kotlin Compiler Warning"},{"name":"%s","displayName":"Kotlin compiler: %s"}],"severity":"WARNING","problemDetails":"%s","contextualLabel":"Kotlin compiler warning","locations":[{"path":"%s","line":%s,"column":3,"length":4},{"taskPath":"%s"}]}' \
        "$diagnostic" "$diagnostic" "$message" "$path" "$line" "$task"
}

gradle_warning() {
    local group="$1"
    local label="$2"
    local task="$3"
    local severity="${4:-WARNING}"
    printf '{"problemId":[{"name":"Gradle","displayName":"Gradle"},{"name":"%s","displayName":"%s"},{"name":"Some problem","displayName":"Some problem"}],"severity":"%s","problemDetails":"This will fail with an error in Gradle 10.","contextualLabel":"%s","locations":[{"taskPath":"%s"}]}' \
        "$group" "$group" "$severity" "$label" "$task"
}

keep_in() {
    (cd "$sandbox/$1" && build_warnings keep)
}

# Each report written since the recipe started is kept once; one already on disk is not this run's.
write_problems_report library "$(gradle_warning Deprecation 'Stale deprecation.' ':old')"
touch -t 202601010000 "$sandbox/library/build/reports/problems/problems-report.html"
build_warnings start
keep_in library
[ ! -e "$pipeline_problems_reports_dir/kept-reports.tsv" ]
sleep 1
write_problems_report library "$(kotlin_warning DEPRECATION "$sandbox/library/src/main/kotlin/Old.kt" 7 "'fun old()' is deprecated." ':core:compileKotlin'),$(kotlin_warning DEPRECATION "$sandbox/library/src/main/kotlin/Old.kt" 7 "'fun old()' is deprecated." ':core:compileTestFixturesKotlin'),$(kotlin_warning USELESS_CAST "$sandbox/library/src/main/kotlin/Cast.kt" 12 'Cast is redundant.' ':core:compileKotlin'),$(gradle_warning Deprecation 'The Configuration.setVisible(boolean) method has been deprecated.' ':core:versionCatalogUpdate'),$(gradle_warning Deprecation 'The Configuration.setVisible(boolean) method has been deprecated.' ':api:versionCatalogUpdate'),$(gradle_warning Invocation 'Task not found.' ':core' ERROR)"
keep_in library
keep_in library
[ "$(wc -l < "$pipeline_problems_reports_dir/kept-reports.tsv")" -eq 1 ]

# A later invocation in the same recipe overwrites the report: the copy kept before it still counts.
sleep 1
write_problems_report service "$(kotlin_warning UNUSED_EXPRESSION "$sandbox/service/src/main/kotlin/Unit.kt" 24 'Expression is unused.' ':app:compileKotlin')"
keep_in service
sleep 1
write_problems_report service "$(gradle_warning Deprecation 'The Configuration.setVisible(boolean) method has been deprecated.' ':app:jibDockerBuild'),$(gradle_warning 'Configuration Cache' 'Configuration Cache warn mode is ENABLED.' ':app:jibDockerBuild')"
keep_in service
sleep 1
mkdir -p "$sandbox/broken/build/reports/problems"
echo '<html>no diagnostics</html>' > "$sandbox/broken/build/reports/problems/problems-report.html"
keep_in broken

actual=$(print_warnings_summary)
expected=$(cat <<'OUTPUT'

╔══════════════════════════════════════════════════════════════════════════════
║ WARNINGS
╠══════════════════════════════════════════════════════════════════════════════
║
║  Up-to-date tasks report nothing: these are the warnings of the tasks this run executed.
║
║ KOTLIN (3)
║ ▸ library
║    DEPRECATION src/main/kotlin/Old.kt:7: 'fun old()' is deprecated.
║    USELESS_CAST src/main/kotlin/Cast.kt:12: Cast is redundant.
║ ▸ service
║    UNUSED_EXPRESSION src/main/kotlin/Unit.kt:24: Expression is unused.
║
║ GRADLE DEPRECATIONS (1)
║    The Configuration.setVisible(boolean) method has been deprecated. (library, service; tasks versionCatalogUpdate, jibDockerBuild)
║
║ OTHER (1)
║    Configuration Cache: Configuration Cache warn mode is ENABLED. (service; task jibDockerBuild)
║
║ UNREADABLE PROBLEMS REPORTS
║ ▸ broken
║
╚══════════════════════════════════════════════════════════════════════════════
OUTPUT
)
diff -u <(printf '%s\n' "$expected") <(printf '%s\n' "$actual")

# A repo with many compiler warnings lists the first ones and counts the rest by diagnostic.
: > "$pipeline_problems_reports_dir/kept-reports.tsv"
build_warnings start
many=""
for line in $(seq 1 23); do
    many="$many${many:+,}$(kotlin_warning "$([ "$line" -le 21 ] && echo DEPRECATION || echo USELESS_CAST)" "$sandbox/big/A.kt" "$line" 'Warned.' ':compileKotlin')"
done
sleep 1
write_problems_report big "$many"
keep_in big
summary=$(cd "$sandbox" && build_warnings summary)
[ "$(printf '%s\n' "$summary" | grep -c '^   DEPRECATION A.kt:')" -eq 20 ]
printf '%s\n' "$summary" | grep -Fx '   … and 3 more (DEPRECATION 1, USELESS_CAST 2)' >/dev/null

# No warnings: one line saying so; outside a pipeline nothing happens; a wrong command is refused.
: > "$pipeline_problems_reports_dir/kept-reports.tsv"
print_warnings_summary | grep -Fx '║  No warnings from the tasks this run executed (up-to-date tasks report none).' >/dev/null
[ -z "$(cd "$sandbox/library" && bash "$scripts/build-warnings.sh" keep && bash "$scripts/build-warnings.sh" summary)" ]
if bash "$scripts/build-warnings.sh" restart 2>/dev/null; then exit 1; fi

# Every recipe the pipeline runs keeps the report its Gradle invocations wrote, including one that fails.
source <(sed -n '/^run_command_with_live_logging()/,/^}/p; /^run_just_recipe_with_gradle_lock_retry()/,/^}/p' "$scripts/workspace.sh")
last_recipe_log_file=""
write_problems_report recipe "$(kotlin_warning USELESS_CAST "$sandbox/recipe/B.kt" 3 'Cast is redundant.' ':compileKotlin')"
mv "$sandbox/recipe/build/reports/problems/problems-report.html" "$sandbox/report.html"
printf 'build:\n    cp ../report.html build/reports/problems/problems-report.html && false\n' > "$sandbox/recipe/justfile"
cd "$sandbox/recipe"
if run_just_recipe_with_gradle_lock_retry build >/dev/null; then exit 1; fi
rm -f "$last_recipe_log_file"
cd "$sandbox"
(cd "$sandbox" && build_warnings summary) | grep -Fx '   USELESS_CAST B.kt:3: Cast is redundant.' >/dev/null
echo PASS
