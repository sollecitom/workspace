#!/usr/bin/env bash
# Run from a service repository. A pinned base can be pulled and verified by the
# same Docker daemon Jib uses for output, including when Java lacks registry access.
set -euo pipefail

base=$(awk -F= '$1 == "dockerBaseImageParam" { print $2; exit }' gradle.properties)
if [[ "$base" =~ ^([^@]+)@(sha256:[0-9a-f]{64})$ && "$base" != *://* ]]; then
    repository=${BASH_REMATCH[1]}
    digest=${BASH_REMATCH[2]}
    if [[ "${repository##*/}" == *:* ]]; then repository=${repository%:*}; fi
    ref="$repository@$digest"
    if ! docker image inspect "$ref" >/dev/null 2>&1; then
        docker pull "$ref"
    fi
    set -- "-PdockerBaseImageParam=docker://$ref" "$@"
fi
exec ./gradlew --no-configuration-cache "$@" jibDockerBuild containerBasedServiceTest securityScan
