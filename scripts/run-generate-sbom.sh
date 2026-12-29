#!/usr/bin/env bash
set -euo pipefail

repo_name="${1:-}"
# The aggregate SBOM to write: cyclonedxBom, what ships (build/reports/sbom/cyclonedx.json), or licenseAuditBom, everything
# the licence audit checks (build/reports/license-audit/cyclonedx/bom.json).
sbom_task="${2:-cyclonedxBom}"
if [ -z "$repo_name" ]; then
    echo "Usage: run-generate-sbom.sh <repo-name> [cyclonedxBom|licenseAuditBom]" >&2
    exit 2
fi
case "$sbom_task" in
    cyclonedxBom|licenseAuditBom) ;;
    *) echo "Unknown SBOM task '$sbom_task' (supported: cyclonedxBom, licenseAuditBom)" >&2; exit 2 ;;
esac

max_workers="${LICENSE_AUDIT_MAX_WORKERS:-}"
if [ -z "$max_workers" ]; then
    case "$repo_name" in
        swissknife) max_workers=1 ;;
        *) max_workers=2 ;;
    esac
fi

extra=()
if [ "${FORCE_LICENSE_AUDIT:-}" = 1 ]; then extra+=(--rerun-tasks); fi

exec ./gradlew ${extra[@]+"${extra[@]}"} \
    --quiet \
    --warning-mode none \
    --no-parallel \
    --max-workers="$max_workers" \
    -Dkotlin.compiler.execution.strategy=in-process \
    "$sbom_task" \
    --init-script ../scripts/cyclonedx-init.gradle
