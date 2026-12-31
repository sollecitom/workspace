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
# Jib runs `docker` inside a reused Gradle daemon, which resolves bare names against the PATH it started with, not this shell's.
docker_executable=$(command -v docker) || { echo "docker is not on PATH; Jib needs it to load the image." >&2; exit 1; }
# Gradle overwrites the build's problems report; keep it for the workspace pipeline's warnings summary.
bash "$(dirname "$0")/build-warnings.sh" keep
exec ./gradlew --no-configuration-cache "-Djib.dockerClient.executable=$docker_executable" "$@" jibDockerBuild containerBasedServiceTest securityScan
