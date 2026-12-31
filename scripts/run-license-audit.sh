#!/usr/bin/env bash
set -euo pipefail

workspace_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tools_dir="$workspace_root/tools"
binary="$tools_dir/modules/license-audit/app/build/install/tools-license-audit-app/bin/tools-license-audit-app"

(
    cd "$tools_dir"
    ./gradlew --quiet --warning-mode none --no-configuration-cache :tools-license-audit-app:installDist
)

# The runner runs on the JDK its Gradle compiled it for, tools' JDK version, whatever this shell's JAVA_HOME is.
source "$workspace_root/scripts/jdk-version.sh"
jdk_version=$(daemon_jdk_version "$tools_dir")
java_home=$(/usr/libexec/java_home -v "$jdk_version")
JAVA_HOME="$java_home" exec "$binary" workspace "$@"
