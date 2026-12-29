#!/usr/bin/env bash
set -euo pipefail

repo_name="${1:-}"
if [ -z "$repo_name" ]; then
    echo "Usage: run-generate-sbom.sh <repo-name>" >&2
    exit 2
fi

max_workers="${LICENSE_AUDIT_MAX_WORKERS:-}"
if [ -z "$max_workers" ]; then
    case "$repo_name" in
        swissknife) max_workers=1 ;;
        *) max_workers=2 ;;
    esac
fi

extra=()
if [ "${FORCE_LICENSE_AUDIT:-}" = 1 ]; then extra+=(--rerun-tasks); fi

# Writes the repo's aggregate SBOM to build/reports/cyclonedx/bom.json, which the licence audit reads.
exec ./gradlew ${extra[@]+"${extra[@]}"} \
    --quiet \
    --warning-mode none \
    --no-parallel \
    --max-workers="$max_workers" \
    -Dkotlin.compiler.execution.strategy=in-process \
    cyclonedxBom \
    --init-script ../scripts/cyclonedx-init.gradle
