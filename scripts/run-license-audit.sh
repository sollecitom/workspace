#!/usr/bin/env bash
set -euo pipefail

workspace_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tools_dir="$workspace_root/tools"
binary="$tools_dir/modules/license-audit/app/build/install/tools-license-audit-app/bin/tools-license-audit-app"

source "$workspace_root/scripts/jdk-version.sh"
source "$workspace_root/scripts/jdk-installs.sh"

# Gradle and the runner run on the workspace's verified install of tools' JDK version, which compiles the runner, whatever this shell's JAVA_HOME is.
(
    cd "$tools_dir"
    with_workspace_jdk "$tools_dir" ./gradlew --quiet --warning-mode none --no-configuration-cache :tools-license-audit-app:installDist
)
jdk_version=$(daemon_jdk_version "$tools_dir")
java_home=$(workspace_jdk_home "$jdk_version")
JAVA_HOME="$java_home" exec "$binary" workspace "$@"
