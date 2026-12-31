#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
cd "$work_dir"

pipeline_update_summary_file="$work_dir/summary"
# No JDK move is in flight, so nothing is backed up before .trivyignore changes.
jdk_candidate=""
source <(sed -n '/^remove_stale_accepted_vulnerabilities()/,/^}/p' "$script_dir/workspace.sh")

mkdir -p service/security-scan/build/security-scan migrator/security-scan/build/security-scan
cat > .trivyignore <<'EOF'
# Accepted vulnerabilities
CVE-2026-0001 # stale in every image
CVE-2026-0002 # still reported by the migrator image
CVE-2026-00011 # shares a prefix with a stale entry
EOF
printf 'CVE-2026-0001\nCVE-2026-0002\n' > service/security-scan/build/security-scan/stale-accepted-vulnerabilities.txt
printf 'CVE-2026-0001\n' > migrator/security-scan/build/security-scan/stale-accepted-vulnerabilities.txt

WORKSPACE_SCAN_RUN=fixture
touch service/security-scan/build.gradle.kts migrator/security-scan/build.gradle.kts
report=build/security-scan/stale-accepted-vulnerabilities.txt
echo fixture > "service/security-scan/$report.run"
cp .trivyignore original
remove_stale_accepted_vulnerabilities svc
cmp original .trivyignore
echo previous > "migrator/security-scan/$report.run"
remove_stale_accepted_vulnerabilities svc
cmp original .trivyignore
echo fixture > "migrator/security-scan/$report.run"

echo "svc: No dependencies were updated." > "$pipeline_update_summary_file"
remove_stale_accepted_vulnerabilities svc > /dev/null

expected='# Accepted vulnerabilities
CVE-2026-0002 # still reported by the migrator image
CVE-2026-00011 # shares a prefix with a stale entry'
[ "$(cat .trivyignore)" = "$expected" ] || { echo "FAIL: unexpected .trivyignore:"; cat .trivyignore; exit 1; }
expected_summary='svc
  Accepted vulnerability CVE-2026-0001 removed from .trivyignore: no image reports it any more.'
[ "$(cat "$pipeline_update_summary_file")" = "$expected_summary" ] || { echo "FAIL: unexpected update summary:"; cat "$pipeline_update_summary_file"; exit 1; }

: > service/security-scan/build/security-scan/stale-accepted-vulnerabilities.txt
echo "other" > "$pipeline_update_summary_file"
echo "  Dependency x: 1 → 2" >> "$pipeline_update_summary_file"
remove_stale_accepted_vulnerabilities other > /dev/null
expected_summary='other
  Dependency x: 1 → 2
  .trivyignore: no stale entries (2 accepted).'
[ "$(cat "$pipeline_update_summary_file")" = "$expected_summary" ] || { echo "FAIL: unexpected update summary when nothing is stale:"; cat "$pipeline_update_summary_file"; exit 1; }

echo "PASS"
