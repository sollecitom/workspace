#!/usr/bin/env bash
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
source "$scripts/release-age.sh"
source <(sed -n '/^sanitize_gradle_output()/,/^}/p; /^append_workspace_event()/,/^}/p; /^release_age_lines()/,/^}/p; /^release_age_lines_of_last_recipe()/,/^}/p; /^arrange_update_summary_lines()/,/^}/p; /^release_age_allowed_lines_kept_for()/,/^}/p; /^keep_release_age_allowed_lines()/,/^}/p; /^module_update_summary()/,/^}/p; /^append_module_summary()/,/^}/p; /^print_summary_lines()/,/^}/p; /^print_update_lines()/,/^}/p; /^print_update_summary()/,/^}/p; /^append_unused_release_age_names()/,/^}/p; /^print_summary_box()/,/^}/p' "$scripts/workspace.sh")
summary_file=$(mktemp)
sandbox=$(mktemp -d)
# workspace.sh declares it at the top; module_update_summary reads it, with nothing kept until a run keeps 'Allowing' lines.
pipeline_release_age_allowed_file=""
trap 'unlink "$summary_file"; rm -rf "$sandbox"' EXIT

append_module_summary "$summary_file" workspace "Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle
Holding back JDK build jdk-27.0.2+3 until 2027-01-05 10:00 UTC (published 2026-12-29 10:00 UTC; minimum release age 7d); to take it now, add --skip-release-age-for=jdk
Allowing JDK build jdk-27.0.1+1 before its minimum release age: --skip-release-age-for=jdk" ""
append_module_summary "$summary_file" gradle-plugins "currentVersion: 1 → 2
jib-plugin: 3 → 4
Gradle: 8 → 9" ""
append_module_summary "$summary_file" swissknife "Container image nats: 1 → 2
Dependency sollecitom-gradle-plugins: 1 → 2
Dependency sollecitom.third: 3 → 4
Dependency sollecitomish: 5 → 6
Dependency org-json: 2 → 3
Allowing container image pulsar 5.0.4 before its minimum release age: --skip-release-age-for=pulsar" ""
append_module_summary "$summary_file" pillar "sollecitom-swissknife: 2 → 3
Holding back org.example:library: not upgrading to 2.0.0 (currently 1.4.0) until 2027-01-02 10:00 UTC (published 2026-12-26 10:00 UTC by https://repo.example; minimum release age 7d); to take it now, add --skip-release-age-for=org.example:library" ""
append_module_summary "$summary_file" tools "Holding back Gradle: not upgrading to 9.10.0 (currently 9.9.4) until 2027-01-03 10:00 UTC (published 2026-12-27 10:00 UTC; minimum release age 7d); to take it now, add --skip-release-age-for=gradle" ""
append_module_summary "$summary_file" service "JDK: 25 → 27
Gradle: 8 → 9" ""
printf '  %s\n' '.trivyignore: no stale entries (0 accepted).' >> "$summary_file"
append_module_summary "$summary_file" other "" "No dependencies were updated."
# A name that let nothing in during the run, by the run-wide record of what each name let in, gets a group of its own under Held back, after every repo,
# never a second group for the workspace.
allowed_file="$sandbox/allowed"
printf 'workspace\tAllowing JDK build jdk-27.0.1+1 before its minimum release age: --skip-release-age-for=jdk\nswissknife\tAllowing container image pulsar 5.0.4 before its minimum release age: --skip-release-age-for=pulsar\n' > "$allowed_file"
WORKSPACE_SKIP_RELEASE_AGE_FOR="gradle,jdk,org.example:other,pulsar" append_unused_release_age_names "$summary_file" "$allowed_file"

actual=$(print_summary_box "UPDATE SUMMARY" "No changes." print_update_lines)
expected=$(cat <<'OUTPUT'

╔══════════════════════════════════════════════════════════════════════════════
║ UPDATE SUMMARY
╠══════════════════════════════════════════════════════════════════════════════
║
║ INTERNAL PROJECTS
║ ▸ gradle-plugins
║    currentVersion: 1 → 2
║ ▸ swissknife
║    Dependency sollecitom-gradle-plugins: 1 → 2
║    Dependency sollecitom.third: 3 → 4
║ ▸ pillar
║    sollecitom-swissknife: 2 → 3
║
║ OTHER UPDATES
║ ▸ workspace
║    Allowing JDK build jdk-27.0.1+1 before its minimum release age: --skip-release-age-for=jdk
║ ▸ gradle-plugins
║    jib-plugin: 3 → 4
║    Gradle: 8 → 9
║ ▸ swissknife
║    Container image nats: 1 → 2
║    Dependency sollecitomish: 5 → 6
║    Dependency org-json: 2 → 3
║    Allowing container image pulsar 5.0.4 before its minimum release age: --skip-release-age-for=pulsar
║ ▸ service
║    JDK: 25 → 27
║    Gradle: 8 → 9
║    .trivyignore: no stale entries (0 accepted).
║
║ HELD BACK
║ ▸ workspace
║    Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle
║    Holding back JDK build jdk-27.0.2+3 until 2027-01-05 10:00 UTC (published 2026-12-29 10:00 UTC; minimum release age 7d); to take it now, add --skip-release-age-for=jdk
║ ▸ pillar
║    Holding back org.example:library: not upgrading to 2.0.0 (currently 1.4.0) until 2027-01-02 10:00 UTC (published 2026-12-26 10:00 UTC by https://repo.example; minimum release age 7d); to take it now, add --skip-release-age-for=org.example:library
║ ▸ tools
║    Holding back Gradle: not upgrading to 9.10.0 (currently 9.9.4) until 2027-01-03 10:00 UTC (published 2026-12-27 10:00 UTC; minimum release age 7d); to take it now, add --skip-release-age-for=gradle
║ ▸ --skip-release-age-for
║    --skip-release-age-for=gradle changed nothing: no update step held it back for its minimum release age in this run
║    --skip-release-age-for=org.example:other changed nothing: no update step held it back for its minimum release age in this run
║
║ UNCHANGED
║ ▸ other: No dependencies were updated.
║
╚══════════════════════════════════════════════════════════════════════════════
OUTPUT
)
diff -u <(printf '%s\n' "$expected") <(printf '%s\n' "$actual")
# Every name let something in: no group.
: > "$summary_file"
append_module_summary "$summary_file" swissknife "Allowing container image pulsar 5.0.4 before its minimum release age: --skip-release-age-for=pulsar" ""
WORKSPACE_SKIP_RELEASE_AGE_FOR=pulsar append_unused_release_age_names "$summary_file" "$allowed_file"
WORKSPACE_SKIP_RELEASE_AGE_FOR="" append_unused_release_age_names "$summary_file" "$allowed_file"
[ "$(grep -c 'skip-release-age-for' "$summary_file")" -eq 1 ]
# What a name let in counts from the run-wide record, though the summary no longer shows it (a failed JDK move's rerun emptied it).
: > "$summary_file"
WORKSPACE_SKIP_RELEASE_AGE_FOR=pulsar append_unused_release_age_names "$summary_file" "$allowed_file"
[ ! -s "$summary_file" ]

# The printed summary shows each held release with the time left, worked out as it prints, and leaves every other line as it is.
until=$(release_age_until_time $(( $(date -u +%s) + 2 * 24 * 60 * 60 + 3 * 60 * 60 - 120 )))
printf 'tools\n  Holding back Gradle: not upgrading to 9.10.0 (currently 9.9.4) until %s (published x; minimum release age 7d); to take it now, add --skip-release-age-for=gradle\n  Gradle: 8 → 9\n' "$until" > "$summary_file"
[ "$(print_update_summary < "$summary_file")" = "║ OTHER UPDATES
║ ▸ tools
║    Gradle: 8 → 9
║
║ HELD BACK
║ ▸ tools
║    Holding back Gradle: not upgrading to 9.10.0 (currently 9.9.4) for 2d 3h more, until $until (published x; minimum release age 7d); to take it now, add --skip-release-age-for=gradle" ]

# A single group must not leave empty headings. Other reports retain the plain layout.
printf 'service\n  Dependency sollecitom-pillar: 1 → 2\n' > "$summary_file"
[ "$(print_update_lines < "$summary_file")" = '║ INTERNAL PROJECTS
║ ▸ service
║    Dependency sollecitom-pillar: 1 → 2' ]
[ "$(print_summary_lines < "$summary_file")" = '║ ▸ service
║    Dependency sollecitom-pillar: 1 → 2' ]
printf 'service\n  Gradle: 8 → 9\n' > "$summary_file"
[ "$(print_update_lines < "$summary_file")" = '║ OTHER UPDATES
║ ▸ service
║    Gradle: 8 → 9' ]
: > "$summary_file"
print_summary_box "UPDATE SUMMARY" "No changes." print_update_lines | grep -Fx '║  No changes.' >/dev/null

# Every release a recipe held back or let in by name reaches its repo's summary, whatever indentation and colour its step printed, even when the repo's own
# updateSummary task prints nothing (gradle-plugins' own build doesn't read the update's events): each line once, and the releases let in last. A line
# letting a release in by an override, not a name, isn't one of them.
last_recipe_log_file="$sandbox/recipe.log"
printf '%b' '> Task :versionCatalogUpdate\r\n\033[33mHolding back org.example:library: not upgrading to 2.0.0 (currently 1.4.0) until 2027-01-02 10:00 UTC (published x); to take it now, add --skip-release-age-for=org.example:library\033[0m\r\n' \
    'Allowing plugin org.jetbrains.kotlin.jvm 2.5.10 before its minimum release age: --skip-release-age-for=org.jetbrains.kotlin.jvm\n' \
    'Holding back Gradle: not upgrading to 9.10.0 (currently 9.9.4) until later\n' \
    '  Holding back container image pulsar: not upgrading to 5.0.3 (currently 5.0.2) until later\n' \
    'Allowing JDK build jdk-27.0.2+3 before its minimum release age: the owner moves now\n' \
    '  pulsar: 5.0.2 (up to date)\n' \
    'Holding back org.example:library: not upgrading to 2.0.0 (currently 1.4.0) until 2027-01-02 10:00 UTC (published x); to take it now, add --skip-release-age-for=org.example:library\n' \
    'Allowing plugin org.jetbrains.kotlin.jvm 2.5.10 before its minimum release age: --skip-release-age-for=org.jetbrains.kotlin.jvm\n' > "$last_recipe_log_file"
collect_module_summary() { printf '%s\n' "Dependency org-json: 2 → 3"; }
jdk_held_lines=""
jdk_allowed_lines=""
# Taken into a variable first, so an error inside the summary fails the test instead of only shortening the text compared.
module_summary=$(module_update_summary gradle-plugins)
[ "$module_summary" = 'Dependency org-json: 2 → 3
Holding back org.example:library: not upgrading to 2.0.0 (currently 1.4.0) until 2027-01-02 10:00 UTC (published x); to take it now, add --skip-release-age-for=org.example:library
Holding back Gradle: not upgrading to 9.10.0 (currently 9.9.4) until later
Holding back container image pulsar: not upgrading to 5.0.3 (currently 5.0.2) until later
Allowing plugin org.jetbrains.kotlin.jvm 2.5.10 before its minimum release age: --skip-release-age-for=org.jetbrains.kotlin.jvm' ]
collect_module_summary() { :; }
[ "$(module_update_summary gradle-plugins | grep -c '^Holding back')" -eq 3 ]
# A line letting a release in early is kept for the rest of the run: a failed JDK move's rerun, whose update finds the release already current, still shows it.
pipeline_release_age_allowed_file="$sandbox/run-allowed"
: > "$pipeline_release_age_allowed_file"
module_update_summary gradle-plugins > /dev/null
: > "$last_recipe_log_file"
[ "$(module_update_summary gradle-plugins)" = 'Allowing plugin org.jetbrains.kotlin.jvm 2.5.10 before its minimum release age: --skip-release-age-for=org.jetbrains.kotlin.jvm' ]
[ -z "$(module_update_summary swissknife)" ]
pipeline_release_age_allowed_file=""
# The workspace's own summary adds the JDK holds first and the JDK builds let in early last.
: > "$last_recipe_log_file"
jdk_held_lines="Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle"
jdk_allowed_lines="Allowing JDK build jdk-27.0.2+3 before its minimum release age: --skip-release-age-for=jdk"
collect_module_summary() { printf '%s\n' "Allowing Java image example/java:27-x@sha256:1 before its minimum release age: --skip-release-age-for=example/java" "Gradle: 8 → 9"; }
[ "$(module_update_summary workspace)" = 'Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle
Gradle: 8 → 9
Allowing Java image example/java:27-x@sha256:1 before its minimum release age: --skip-release-age-for=example/java
Allowing JDK build jdk-27.0.2+3 before its minimum release age: --skip-release-age-for=jdk' ]
[ "$(module_update_summary gradle-plugins | grep -c 'JDK')" -eq 0 ]

# Each JDK build the requirements step's install held back or let in early is kept for the summary, beside the JDK lines already kept, and the step's status
# is kept too.
source <(sed -n '/^keep_jdk_held_line()/,/^}$/p' "$scripts/jdk-version.sh")
source <(sed -n '/^ensure_workspace_requirements()/,/^}/p; /^keeping_jdk_summary_lines()/,/^}/p' "$scripts/workspace.sh")
start_dir="$sandbox"
modules="workspace"
mkdir -p "$sandbox/scripts"
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "Holding back JDK build jdk-27.0.3+1 until later" "Allowing JDK build jdk-27.0.2+3 before its minimum release age: --skip-release-age-for=jdk" >> "$WORKSPACE_JDK_SUMMARY_LINES_FILE"' 'exit 4' > "$sandbox/scripts/ensure-workspace-requirements.sh"
jdk_held_lines="Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle"
jdk_allowed_lines=""
ensure_workspace_requirements update && status=0 || status=$?
[ "$status" -eq 4 ]
[ "$jdk_held_lines" = 'Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle
Holding back JDK build jdk-27.0.3+1 until later' ]
[ "$jdk_allowed_lines" = 'Allowing JDK build jdk-27.0.2+3 before its minimum release age: --skip-release-age-for=jdk' ]
echo PASS
