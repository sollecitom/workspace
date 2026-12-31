#!/usr/bin/env bash
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
source <(sed -n '/^sanitize_gradle_output()/,/^}/p; /^append_workspace_event()/,/^}/p; /^held_release_lines()/,/^}/p; /^record_held_releases_of_last_recipe()/,/^}/p; /^append_module_summary()/,/^}/p; /^print_summary_lines()/,/^}/p; /^print_update_lines()/,/^}/p; /^print_summary_box()/,/^}/p' "$scripts/workspace.sh")
summary_file=$(mktemp)
trap 'unlink "$summary_file"' EXIT

append_module_summary "$summary_file" workspace "Holding back JDK 28: Gradle 9.9.4 lists Java up to 27 for running Gradle" ""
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
echo PASS
