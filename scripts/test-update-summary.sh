#!/usr/bin/env bash
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
source <(sed -n '/^sanitize_gradle_output()/,/^}/p; /^append_workspace_event()/,/^}/p; /^held_release_lines()/,/^}/p; /^record_held_releases_of_last_recipe()/,/^}/p; /^append_module_summary()/,/^}/p; /^print_summary_lines()/,/^}/p; /^print_update_lines()/,/^}/p; /^print_summary_box()/,/^}/p' "$scripts/workspace.sh")
summary_file=$(mktemp)
sandbox=$(mktemp -d)
trap 'unlink "$summary_file"; rm -rf "$sandbox"' EXIT

append_module_summary "$summary_file" workspace "Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle
Holding back JDK build jdk-27.0.2+3 until 2027-01-05T10:00:00Z (published 2026-12-29T10:00:00Z; minimum release age 7 days); to take it now, run \`just update-workspace --skip-jvm-release-age\`" ""
append_module_summary "$summary_file" gradle-plugins "currentVersion: 1 → 2
jib-plugin: 3 → 4
Gradle: 8 → 9" ""
append_module_summary "$summary_file" swissknife "Container image nats: 1 → 2
Dependency sollecitom-gradle-plugins: 1 → 2
Dependency sollecitom.third: 3 → 4
Dependency sollecitomish: 5 → 6
Dependency org-json: 2 → 3" ""
append_module_summary "$summary_file" pillar "sollecitom-swissknife: 2 → 3
Holding back org.example:library:2.0.0 until 2027-01-02T10:00:00Z (published 2026-12-26T10:00:00Z by https://repo.example; minimum release age 7d)" ""
append_module_summary "$summary_file" tools "Holding back Gradle 9.10.0 until 2027-01-03 10:00 UTC (published 2026-12-27 10:00 UTC; minimum release age 7 days)" ""
append_module_summary "$summary_file" service "JDK: 25 → 27
Gradle: 8 → 9" ""
printf '  %s\n' '.trivyignore: no stale entries (0 accepted).' >> "$summary_file"
append_module_summary "$summary_file" other "" "No dependencies were updated."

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
║ ▸ gradle-plugins
║    jib-plugin: 3 → 4
║    Gradle: 8 → 9
║ ▸ swissknife
║    Container image nats: 1 → 2
║    Dependency sollecitomish: 5 → 6
║    Dependency org-json: 2 → 3
║ ▸ service
║    JDK: 25 → 27
║    Gradle: 8 → 9
║    .trivyignore: no stale entries (0 accepted).
║
║ HELD BACK
║ ▸ workspace
║    Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle
║    Holding back JDK build jdk-27.0.2+3 until 2027-01-05T10:00:00Z (published 2026-12-29T10:00:00Z; minimum release age 7 days); to take it now, run `just update-workspace --skip-jvm-release-age`
║ ▸ pillar
║    Holding back org.example:library:2.0.0 until 2027-01-02T10:00:00Z (published 2026-12-26T10:00:00Z by https://repo.example; minimum release age 7d)
║ ▸ tools
║    Holding back Gradle 9.10.0 until 2027-01-03 10:00 UTC (published 2026-12-27 10:00 UTC; minimum release age 7 days)
║
║ UNCHANGED
║ ▸ other: No dependencies were updated.
║
╚══════════════════════════════════════════════════════════════════════════════
OUTPUT
)
diff -u <(printf '%s\n' "$expected") <(printf '%s\n' "$actual")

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
# Every release a recipe held back reaches the summary once, in order, whatever indentation and colour its step printed.
workspace_events_file=$(mktemp)
last_recipe_log_file=$(mktemp)
printf '%b' '> Task :versionCatalogUpdate\r\n\033[33mHolding back org.example:library:2.0.0 until later\033[0m\r\n' \
    'Holding back Gradle 9.10.0 until later\n' \
    '  Holding back container image pulsar 5.0.3 until later\n' \
    '  pulsar: 5.0.2 (up to date)\n' \
    'Holding back org.example:library:2.0.0 until later\n' > "$last_recipe_log_file"
record_held_releases_of_last_recipe
[ "$(cat "$workspace_events_file")" = 'Holding back org.example:library:2.0.0 until later
Holding back Gradle 9.10.0 until later
Holding back container image pulsar 5.0.3 until later' ]
unlink "$workspace_events_file"
unlink "$last_recipe_log_file"

# Each JDK build the requirements step's install held back is kept for the summary, beside the JDK holds already kept, and the step's status is kept too.
source <(sed -n '/^keep_jdk_held_line()/,/^}$/p' "$scripts/jdk-version.sh")
source <(sed -n '/^ensure_workspace_requirements()/,/^}/p' "$scripts/workspace.sh")
start_dir="$sandbox"
modules="workspace"
mkdir -p "$sandbox/scripts"
printf '%s\n' '#!/usr/bin/env bash' 'echo "Holding back JDK build jdk-27.0.2+3 until later; to take it now" >> "$WORKSPACE_JDK_HELD_LINES_FILE"' 'exit 4' > "$sandbox/scripts/ensure-workspace-requirements.sh"
jdk_held_lines="Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle"
ensure_workspace_requirements update && status=0 || status=$?
[ "$status" -eq 4 ]
[ "$jdk_held_lines" = 'Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle
Holding back JDK build jdk-27.0.2+3 until later; to take it now' ]
# The run starts its JDK hold lines before the requirements step, so what that step holds back isn't dropped.
pipeline=$(sed -n '/^run_execute_pipeline()/,/^}/p' "$scripts/workspace.sh")
reset_line=$(printf '%s\n' "$pipeline" | grep -n '^    jdk_held_lines=""$' | cut -d: -f1)
requirements_line=$(printf '%s\n' "$pipeline" | grep -n 'ensure_workspace_requirements update$' | cut -d: -f1)
[ "$(printf '%s\n' "$reset_line" | grep -c .)" -eq 1 ] && [ "$reset_line" -lt "$requirements_line" ]
echo PASS
