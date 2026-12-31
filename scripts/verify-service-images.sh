#!/usr/bin/env bash
# Run from a service repository. A pinned base can be pulled and verified by the
# same Docker daemon Jib uses for output, including when Java lacks registry access.
set -euo pipefail

workspace_root="$(cd "$(dirname "$0")/.." && pwd)"
source "$workspace_root/scripts/jdk-version.sh"

base=$(awk -F= '$1 == "dockerBaseImageParam" { print $2; exit }' gradle.properties)
# A service image runs the libraries' bytecode, so its Java major must be the repo's JDK version. This is the one path that builds images, and the last place
# the pin's tag is visible.
jdk_version=$(daemon_jdk_version "$PWD")
base_tag=${base%%@*}
base_tag=${base_tag##*/}
if [[ "$base_tag" != *:* || "${base_tag#*:}" != "$jdk_version"-* ]]; then
    echo "The Java image pinned in gradle.properties, $base, isn't on JDK $jdk_version, the JDK version in $daemon_jvm_properties_path: pin a $jdk_version-<variant> tag (just update-workspace does)" >&2
    exit 1
fi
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
