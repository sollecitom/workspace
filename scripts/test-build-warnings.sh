#!/usr/bin/env bash
set -Eeuo pipefail
# A failing check says which it was: most are bare tests, which print nothing of their own.
trap 'echo "test-build-warnings.sh: the check at line $LINENO failed: $BASH_COMMAND" >&2' ERR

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

# A Kotlin warning as Gradle's own Compilation group reports it, rather than the Kotlin plugin's group.
gradle_kotlin_warning() {
    local path="$1"
    local line="$2"
    local message="$3"
    printf '{"problemId":[{"name":"compilation","displayName":"Compilation"},{"name":"kotlin","displayName":"Kotlin"},{"name":"UNCHECKED_CAST","displayName":"Unchecked cast"}],"severity":"WARNING","problemDetails":"%s","contextualLabel":"Kotlin compiler warning","locations":[{"path":"%s","line":%s},{"taskPath":":core:compileKotlin"}]}' \
        "$message" "$path" "$line"
}

keep_in() {
    (cd "$sandbox/$1" && build_warnings keep)
}

# Sets a file's modification time to the given epoch seconds, fractions included.
set_modified() {
    perl -MTime::HiRes=utime -e 'utime $ARGV[1], $ARGV[1], $ARGV[0] or die "$ARGV[0]: $!\n"' "$1" "$2"
}

# Each report written since the recipe started is kept once; one already on disk is not this run's.
write_problems_report library "$(gradle_warning Deprecation 'Stale deprecation.' ':old')"
touch -t 202601010000 "$sandbox/library/build/reports/problems/problems-report.html"
build_warnings start
keep_in library
[ ! -e "$pipeline_problems_reports_dir/kept-reports.tsv" ]
write_problems_report library "$(kotlin_warning DEPRECATION "$sandbox/library/src/main/kotlin/Old.kt" 7 "'fun old()' is deprecated." ':core:compileKotlin'),$(kotlin_warning DEPRECATION "$sandbox/library/src/main/kotlin/Old.kt" 7 "'fun old()' is deprecated." ':core:compileTestFixturesKotlin'),$(kotlin_warning USELESS_CAST "$sandbox/library/src/main/kotlin/Cast.kt" 12 'Cast is redundant.' ':core:compileKotlin'),$(gradle_kotlin_warning "$sandbox/library/src/main/kotlin/Cast.kt" 15 "Unchecked cast to List<String>."),$(gradle_warning Deprecation 'The Configuration.setVisible(boolean) method has been deprecated.' ':core:versionCatalogUpdate'),$(gradle_warning Deprecation 'The Configuration.setVisible(boolean) method has been deprecated.' ':api:versionCatalogUpdate'),$(gradle_warning Invocation 'Task not found.' ':core' ERROR)"
keep_in library
keep_in library
[ "$(wc -l < "$pipeline_problems_reports_dir/kept-reports.tsv")" -eq 1 ]

# A later invocation in the same recipe overwrites the report: the copy kept before it still counts.
write_problems_report service "$(kotlin_warning UNUSED_EXPRESSION "$sandbox/service/src/main/kotlin/Unit.kt" 24 'Expression is unused.' ':app:compileKotlin')"
keep_in service
write_problems_report service "$(gradle_warning Deprecation 'The Configuration.setVisible(boolean) method has been deprecated.' ':app:jibDockerBuild'),$(gradle_warning 'Configuration Cache' 'Configuration Cache warn mode is ENABLED.' ':app:jibDockerBuild')"
keep_in service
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
║ KOTLIN (4)
║ ▸ library
║    DEPRECATION src/main/kotlin/Old.kt:7: 'fun old()' is deprecated.
║    UNCHECKED_CAST src/main/kotlin/Cast.kt:15: Unchecked cast to List<String>.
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
source <(sed -n '/^run_command_with_live_logging()/,/^}/p; /^recipe_jdk_environment()/,/^}/p; /^recipe_release_age_environment()/,/^}/p; /^run_just_recipe_with_gradle_lock_retry()/,/^}/p' "$scripts/workspace.sh")
# The recipe repos have no daemon file, so their recipes run in the environment they're given.
workspace_root="$sandbox"
source "$scripts/jdk-version.sh"
last_recipe_log_file=""
write_problems_report recipe "$(kotlin_warning USELESS_CAST "$sandbox/recipe/B.kt" 3 'Cast is redundant.' ':compileKotlin')"
mv "$sandbox/recipe/build/reports/problems/problems-report.html" "$sandbox/report.html"
printf 'build:\n    cp ../report.html build/reports/problems/problems-report.html && false\n' > "$sandbox/recipe/justfile"
cd "$sandbox/recipe"
if run_just_recipe_with_gradle_lock_retry build >/dev/null; then exit 1; fi
rm -f "$last_recipe_log_file"
cd "$sandbox"
(cd "$sandbox" && build_warnings summary) | grep -Fx '   USELESS_CAST B.kt:3: Cast is redundant.' >/dev/null

# A recipe retried after a Gradle cache lock keeps the report its retry wrote.
: > "$pipeline_problems_reports_dir/kept-reports.tsv"
rm -f "$sandbox/attempted"
printf 'build:\n    if [ -f ../attempted ]; then cp ../report.html build/reports/problems/problems-report.html; else touch ../attempted; echo "Timeout waiting to lock journal cache"; false; fi\n' > "$sandbox/recipe/justfile"
sleep() { :; }
cd "$sandbox/recipe"
run_just_recipe_with_gradle_lock_retry build >/dev/null
rm -f "$last_recipe_log_file"
cd "$sandbox"
unset -f sleep
[ "$(wc -l < "$pipeline_problems_reports_dir/kept-reports.tsv")" -eq 1 ]

# A report written in the same second as the last start still counts, under the /bin/bash the recipes' scripts run in.
: > "$pipeline_problems_reports_dir/kept-reports.tsv"
second=$(( $(date +%s) - 100 ))
build_warnings start
set_modified "$pipeline_problems_reports_dir/.counted-since" "$second.2"
set_modified "$sandbox/recipe/build/reports/problems/problems-report.html" "$second.7"
(cd "$sandbox/recipe" && WORKSPACE_PROBLEMS_REPORTS_DIR="$pipeline_problems_reports_dir" /bin/bash "$scripts/build-warnings.sh" keep)
[ "$(wc -l < "$pipeline_problems_reports_dir/kept-reports.tsv")" -eq 1 ]
set_modified "$pipeline_problems_reports_dir/.counted-since" "$second.8"
set_modified "$sandbox/recipe/build/reports/problems/problems-report.html" "$second.3"
(cd "$sandbox/recipe" && WORKSPACE_PROBLEMS_REPORTS_DIR="$pipeline_problems_reports_dir" /bin/bash "$scripts/build-warnings.sh" keep)
[ "$(wc -l < "$pipeline_problems_reports_dir/kept-reports.tsv")" -eq 1 ]

# A summary that can't be made says the warnings are unknown, never that there are none, and never fails the run.
mkdir "$sandbox/failing-perl"
printf '#!/bin/sh\necho "Can'"'"'t locate JSON/PP.pm" >&2\nexit 2\n' > "$sandbox/failing-perl/perl"
chmod +x "$sandbox/failing-perl/perl"
PATH="$sandbox/failing-perl:$PATH" print_warnings_summary 2>/dev/null \
    | grep -Fx "║  Could not read the kept problems reports (see the error above), so this run's warnings are unknown." >/dev/null
unknown="║  Could not summarise the warnings (see the error above), so this run's warnings are unknown."
(start_dir="$sandbox/nowhere" && print_warnings_summary 2>/dev/null) | grep -Fx "$unknown" >/dev/null
(pipeline_problems_reports_dir="$sandbox/removed" && print_warnings_summary 2>/dev/null) | grep -Fx "$unknown" >/dev/null

# The recipes' scripts keep the report of each Gradle invocation but their last, which the recipe's own keep takes.
stub_gradlew() {
    local repo="$1"
    printf '#!/usr/bin/env bash\necho "$*" >> gradlew.calls\ncase "$*" in\n    *writePublicationState*) mkdir -p build/publication-state && printf "status=CHANGED\\ntargetVersion=1.0.0\\n" > build/publication-state/publication-state.properties ;;\n    *) cp ../last-invocation-report.html build/reports/problems/problems-report.html ;;\nesac\n' > "$sandbox/$repo/gradlew"
    chmod +x "$sandbox/$repo/gradlew"
}
write_problems_report last "$(gradle_warning Deprecation 'Deprecated in the last invocation.' ':last')"
mv "$sandbox/last/build/reports/problems/problems-report.html" "$sandbox/last-invocation-report.html"
mkdir -p "$sandbox/fake-docker"
printf '#!/bin/sh\nexit 0\n' > "$sandbox/fake-docker/docker"
chmod +x "$sandbox/fake-docker/docker"
for helper in verify-service-images.sh publish-if-changed.sh; do
    : > "$pipeline_problems_reports_dir/kept-reports.tsv"
    build_warnings start
    write_problems_report helped "$(kotlin_warning USELESS_CAST "$sandbox/helped/C.kt" 5 'Cast is redundant.' ':compileKotlin')"
    printf 'currentVersion=1.0.0\ndockerBaseImageParam=example/java:27-base@sha256:%s\n' "$(printf 'a%.0s' {1..64})" > "$sandbox/helped/gradle.properties"
    mkdir -p "$sandbox/helped/gradle" && printf 'toolchainVendor=ADOPTIUM\ntoolchainVersion=27\n' > "$sandbox/helped/gradle/gradle-daemon-jvm.properties"
    stub_gradlew helped
    (cd "$sandbox/helped" && PATH="$sandbox/fake-docker:$PATH" WORKSPACE_PROBLEMS_REPORTS_DIR="$pipeline_problems_reports_dir" bash "$scripts/$helper" >/dev/null 2>&1) || true
    keep_in helped
    summary=$(cd "$sandbox" && build_warnings summary)
    printf '%s\n' "$summary" | grep -Fx '   USELESS_CAST C.kt:5: Cast is redundant.' >/dev/null || { echo "$helper lost the earlier invocation's report" >&2; exit 1; }
    printf '%s\n' "$summary" | grep -F 'Deprecated in the last invocation.' >/dev/null
done

# A pipeline run makes the kept reports' directory, hands it to the recipes, prints the box last and removes the directory.
mkdir -p "$sandbox/workspace/scripts" "$sandbox/workspace/child/build/reports/problems" "$sandbox/workspace/tmp"
cp "$scripts/workspace.sh" "$scripts/jdk-version.sh" "$scripts/jdk-installs.sh" "$scripts/jdk-move.sh" "$scripts/release-age.sh" "$scripts/build-warnings.sh" "$sandbox/workspace/scripts/"
printf '#!/usr/bin/env bash\nexit 0\n' > "$sandbox/workspace/scripts/ensure-workspace-requirements.sh"
write_problems_report first "$(kotlin_warning DEPRECATION "$sandbox/workspace/child/D.kt" 9 "'fun d()' is deprecated." ':compileKotlin')"
write_problems_report second "$(gradle_warning Deprecation 'Deprecated in the second invocation.' ':second')"
cp "$sandbox/first/build/reports/problems/problems-report.html" "$sandbox/workspace/first.html"
cp "$sandbox/second/build/reports/problems/problems-report.html" "$sandbox/workspace/second.html"
printf 'build:\n    cp ../first.html build/reports/problems/problems-report.html && bash ../scripts/build-warnings.sh keep && cp ../second.html build/reports/problems/problems-report.html\n' > "$sandbox/workspace/child/justfile"
output=$(cd "$sandbox/workspace" && env -u WORKSPACE_PROBLEMS_REPORTS_DIR TMPDIR="$sandbox/workspace/tmp" bash scripts/workspace.sh execute child build)
warnings_box=$(printf '%s\n' "$output" | sed -n '/^║ WARNINGS$/,$p')
printf '%s\n' "$warnings_box" | grep -Fx "║    DEPRECATION D.kt:9: 'fun d()' is deprecated." >/dev/null
printf '%s\n' "$warnings_box" | grep -F 'Deprecated in the second invocation.' >/dev/null
[ -z "$(ls "$sandbox/workspace/tmp")" ]
echo PASS
