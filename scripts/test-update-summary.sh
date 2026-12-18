#!/usr/bin/env bash
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
source <(sed -n '/^append_module_summary()/,/^}/p; /^print_summary_lines()/,/^}/p; /^print_update_lines()/,/^}/p; /^print_summary_box()/,/^}/p' "$scripts/workspace.sh")
summary_file=$(mktemp)
trap 'unlink "$summary_file"' EXIT

append_module_summary "$summary_file" workspace "" "No dependencies were updated."
append_module_summary "$summary_file" gradle-plugins "currentVersion: 1 → 2
jib-plugin: 3 → 4
Gradle: 8 → 9" ""
append_module_summary "$summary_file" swissknife "Container image nats: 1 → 2
Dependency sollecitom-gradle-plugins: 1 → 2
Dependency sollecitom.third: 3 → 4
Dependency sollecitomish: 5 → 6
Dependency org-json: 2 → 3" ""
append_module_summary "$summary_file" pillar "sollecitom-swissknife: 2 → 3" ""
append_module_summary "$summary_file" service "Gradle: 8 → 9" ""
printf '  %s\n' 'Java image fallback: kept 27' '.trivyignore: no stale entries (0 accepted).' >> "$summary_file"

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
║    Gradle: 8 → 9
║    Java image fallback: kept 27
║    .trivyignore: no stale entries (0 accepted).
║
║ UNCHANGED
║ ▸ workspace: No dependencies were updated.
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
echo PASS
