#!/usr/bin/env bash
# Checks that the service image verification refuses a Java image pin whose major isn't the repo's JDK version, with Docker and Gradle stubbed.
set -uo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
failures=0
digest="sha256:$(printf 'a%.0s' {1..64})"

fail() { echo "FAILED: $1" >&2; failures=$(( failures + 1 )); }

# A service on the given JDK version, pinning the given image, whose Gradle records that it ran.
service() {
    rm -rf "$sandbox/workspace" "$sandbox/shims" && mkdir -p "$sandbox/workspace/scripts" "$sandbox/workspace/service/gradle" "$sandbox/shims"
    cp "$scripts/verify-service-images.sh" "$scripts/jdk-version.sh" "$scripts/release-age.sh" "$sandbox/workspace/scripts/"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$sandbox/workspace/scripts/build-warnings.sh"
    printf 'toolchainVendor=ADOPTIUM\ntoolchainVersion=%s\n' "$1" > "$sandbox/workspace/service/gradle/gradle-daemon-jvm.properties"
    printf 'dockerBaseImageParam=%s\n' "$2" > "$sandbox/workspace/service/gradle.properties"
    printf '#!/usr/bin/env bash\necho "gradle ran" > ran\n' > "$sandbox/workspace/service/gradlew" && chmod +x "$sandbox/workspace/service/gradlew"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$sandbox/shims/docker" && chmod +x "$sandbox/shims/docker"
}

run() {
    output=$( cd "$sandbox/workspace/service" && PATH="$sandbox/shims:$PATH" bash ../scripts/verify-service-images.sh 2>&1 )
    exit_code=$?
}

# A pin on another major is refused, naming the pin and the JDK version, and no image is built.
service 27 "eclipse-temurin:25-jre-ubi10-minimal@$digest"; run
[ "$exit_code" -ne 0 ] || fail "a pin on another major is refused"
case "$output" in *"eclipse-temurin:25-jre-ubi10-minimal@$digest, isn't on JDK 27, the JDK version in gradle/gradle-daemon-jvm.properties"*) ;; *) fail "the refusal names the pin and the JDK version: $output" ;; esac
[ ! -f "$sandbox/workspace/service/ran" ] || fail "no image is built from a pin on another major"

# A pin with no tag is refused, as its major can't be told.
service 27 "eclipse-temurin@$digest"; run
[ "$exit_code" -ne 0 ] || fail "a pin with no tag is refused"

# A pin on the JDK version builds the image.
service 27 "registry.example:5000/eclipse-temurin:27-jre-ubi10-minimal@$digest"; run
[ "$exit_code" -eq 0 ] && [ -f "$sandbox/workspace/service/ran" ] || fail "a pin on the JDK version builds the image: $output"

if [ "$failures" -gt 0 ]; then
    echo "verify-service-images.sh: $failures check(s) failed" >&2
    exit 1
fi
echo "verify-service-images.sh: all checks passed"
