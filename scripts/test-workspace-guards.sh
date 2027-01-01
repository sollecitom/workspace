#!/usr/bin/env bash
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
cd "$sandbox"
mkdir child
cp "$scripts/../justfile" .
start_dir=$PWD
modules="workspace child"
WORKSPACE_PRODUCERS=child
source <(sed -n '/^validate_workspace_recipes()/,/^}/p; /^property_value()/,/^}/p; /^set_property_value()/,/^}/p; /^restore_base_image_files()/,/^}/p' "$scripts/workspace.sh")

if validate_workspace_recipes build publish; then exit 1; fi
printf 'build:\n    @:\n' > child/justfile
if validate_workspace_recipes build publish; then exit 1; fi
printf 'publish:\n    @:\n' >> child/justfile
validate_workspace_recipes build publish

# update-workspace takes --no-cache and --skip-jvm-release-age alone or together, in either order, and refuses any other flag, naming those it supports.
update_command() { just --justfile justfile --dry-run update-workspace "$@" 2>&1; }
[ "$(update_command)" = "just execute update build publish license-audit-compact cleanup" ]
[ "$(update_command --no-cache)" = "just execute update rebuild publish license-audit-compact cleanup" ]
[ "$(update_command --skip-jvm-release-age)" = "just WORKSPACE_SKIP_JVM_RELEASE_AGE=1 execute update build publish license-audit-compact cleanup" ]
[ "$(update_command --no-cache --skip-jvm-release-age)" = "just WORKSPACE_SKIP_JVM_RELEASE_AGE=1 execute update rebuild publish license-audit-compact cleanup" ]
[ "$(update_command --skip-jvm-release-age --no-cache)" = "just WORKSPACE_SKIP_JVM_RELEASE_AGE=1 execute update rebuild publish license-audit-compact cleanup" ]
for flags in --skip-jvm-release-ages --no-cache--skip-jvm-release-age "--no-cache --fast"; do
    if refusal=$(update_command $flags); then exit 1; fi
    case "$refusal" in *"Unknown flag in '$flags' (supported: --no-cache, --skip-jvm-release-age)"*) ;; *) exit 1 ;; esac
done
# Only that flag lifts the age: a value in the caller's environment never reaches a recipe, while the one update-workspace sets on `just execute` does.
printf '\nshow-jvm-release-age:\n    echo "[$WORKSPACE_SKIP_JVM_RELEASE_AGE]"\n' >> justfile
[ "$(WORKSPACE_SKIP_JVM_RELEASE_AGE=1 just --justfile justfile show-jvm-release-age)" = "[]" ]
[ "$(just --justfile justfile WORKSPACE_SKIP_JVM_RELEASE_AGE=1 show-jvm-release-age)" = "[1]" ]

# A failed run puts back only the pin it wrote, and only while the file still holds it; the rest of the file is never touched.
base_image_current_param="original"
base_image_candidate_param="candidate"
base_image_pin_was_present=1
base_image_properties="$sandbox/child/gradle.properties"
printf 'dockerBaseImageParam=candidate\nother=keep\n' > "$base_image_properties"
restore_base_image_files
grep -qx dockerBaseImageParam=original child/gradle.properties
grep -qx other=keep child/gradle.properties
base_image_properties="$sandbox/child/gradle.properties"
printf 'dockerBaseImageParam=edited\nother=keep\n' > "$base_image_properties"
restore_base_image_files
grep -qx dockerBaseImageParam=edited child/gradle.properties
base_image_pin_was_present=0
base_image_properties="$sandbox/child/gradle.properties"
printf 'dockerBaseImageParam=candidate\nother=keep\n' > "$base_image_properties"
restore_base_image_files
if grep -q '^dockerBaseImageParam=' child/gradle.properties; then exit 1; fi
grep -qx other=keep child/gradle.properties

export HOME="$sandbox/home"
mkdir -p child/gradle
cat > child/gradle/libs.versions.toml <<'TOML'
[versions]
sdk = "1.0.0"
[libraries]
one = { module = "sollecitom.fixture:one", version.ref = "sdk" }
two = { module = "sollecitom.fixture:two", version.ref = "sdk" }
TOML
repo="$HOME/.m2/repository/sollecitom/fixture"
mkdir -p "$repo/one/1.0.1" "$repo/two/1.0.1"
echo '<metadata><latest>1.0.1</latest></metadata>' > "$repo/one/maven-metadata-local.xml"
for artifact in one two; do
    for extension in jar pom; do
        echo fixture > "$repo/$artifact/1.0.1/$artifact-1.0.1.$extension"
    done
done
mv "$repo/two/1.0.1/two-1.0.1.jar" missing
if bash "$scripts/update-internal-catalog-versions.sh" child; then exit 1; fi
grep -qx 'sdk = "1.0.0"' child/gradle/libs.versions.toml
mv missing "$repo/two/1.0.1/two-1.0.1.jar"
bash "$scripts/update-internal-catalog-versions.sh" child
grep -qx 'sdk = "1.0.1"' child/gradle/libs.versions.toml
echo PASS

source <(sed -n '/^write_tracked_state()/,/^PERL$/p; /^PERL$/ { n; p; }' "$scripts/publish-if-changed.sh")
state_file="$sandbox/gradle-state"
tracked_state_file="$sandbox/tracked"
target_version=1.0.1
cat > "$state_file" <<'STATE'
trackedArtifactCount=2
trackedArtifact.1.identity=sollecitom.fixture\:one@jar
trackedArtifact.2.identity=sollecitom.fixture\:one@pom
STATE
write_tracked_state
grep -Fxq 'artifact.2.identity=sollecitom.fixture:one@pom' "$tracked_state_file"
cp "$tracked_state_file" expected
mv "$repo/one/1.0.1/one-1.0.1.jar" missing
if write_tracked_state; then exit 1; fi
cmp expected "$tracked_state_file"
echo "Publication inventory checks passed"
