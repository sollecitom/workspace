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

# update-workspace reads its flags in workspace.sh, in any order: --no-cache swaps build for rebuild, and the minimum release ages and the names taken now reach
# every step through the variables it exports, overwriting any inherited value. It refuses, before anything runs, what can't apply: each refusal of the
# parser (test-release-age.sh), and a name no listed repo updates.
workspace_root="$sandbox"
source "$scripts/jdk-version.sh"
source "$scripts/jdk-installs.sh"
source <(sed -n '/^release_age_names_updated()/,/^}/p; /^parse_update_workspace_flags()/,/^}/p' "$scripts/workspace.sh")
mkdir -p lib/gradle service svc-lib/gradle
cat > lib/gradle/libs.versions.toml <<'TOML'
[versions]
kotlin = "2.5.0"
[libraries]
kotlin-reflect = { module = "org.jetbrains.kotlin:kotlin-reflect", version.ref = "kotlin" }
[plugins]
kotlin-jvm = { id = "org.jetbrains.kotlin.jvm", version.ref = "kotlin" }
TOML
printf 'trivy=0.77.0\npulsar=5.0.2\n' > lib/container-versions.properties
printf 'dockerBaseImageRepository=eclipse-temurin\ndockerBaseImageVariant=jre-x\n' > service/gradle.properties
modules="workspace lib service"
flags_of() {
    (
        WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS=1 WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=1 WORKSPACE_SKIP_RELEASE_AGE_FOR=inherited
        parse_update_workspace_flags "$@" 2>&1
        echo "$update_build_step $WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS $WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS [$WORKSPACE_SKIP_RELEASE_AGE_FOR]"
    )
}
[ "$(flags_of)" = "build 0 0 []" ]
[ "$(flags_of --no-cache)" = "rebuild 0 0 []" ]
[ "$(flags_of --minimum-release-age=7d --no-cache)" = "rebuild 604800 0 []" ]
[ "$(flags_of --jvm-minimum-release-age=36h)" = "build 0 129600 []" ]
[ "$(flags_of --skip-release-age-for=eclipse-temurin,jdk --jvm-minimum-release-age=7d --no-cache --minimum-release-age=90m --skip-release-age-for=gradle)" \
    = "rebuild 5400 604800 [eclipse-temurin,gradle,jdk]" ]
# Every kind of name a listed repo updates: a library (module = "…") and a plugin (id = "…") in a catalog, a container image key, a Java base image
# repository, gradle and jdk.
[ "$(flags_of --minimum-release-age=7d --skip-release-age-for=org.jetbrains.kotlin:kotlin-reflect,org.jetbrains.kotlin.jvm,pulsar,eclipse-temurin,gradle,jdk)" \
    = "build 604800 0 [eclipse-temurin,gradle,jdk,org.jetbrains.kotlin.jvm,org.jetbrains.kotlin:kotlin-reflect,pulsar]" ]
refused_update() {
    local expected="$1" output
    shift
    if output=$( (parse_update_workspace_flags "$@") 2>&1 ); then echo "update-workspace accepted: $*" >&2; exit 1; fi
    case "$output" in *"$expected"*) ;; *) echo "refusing '$*' says: $expected; it said: $output" >&2; exit 1 ;; esac
}
refused_update "--skip-release-age-for: no repo updates 'org.jetbrains.kotlin:kotlin-reflec', 'trivy2' (a name is a library's group:artifact or a plugin id" \
    --minimum-release-age=7d --skip-release-age-for=org.jetbrains.kotlin:kotlin-reflec,pulsar,trivy2
refused_update "--skip-release-age-for: no repo updates 'kotlin'" --minimum-release-age=7d --skip-release-age-for=kotlin
refused_update "Unknown flag '--skip-jvm-release-age' (supported: --no-cache, --minimum-release-age=<duration>, --jvm-minimum-release-age=<duration>, --skip-release-age-for=<name>[,<name>…])" \
    --skip-jvm-release-age
refused_update "Unknown flag '--skip-jvm-release-ages'" --no-cache --skip-jvm-release-ages
refused_update "Unknown flag '--no-cache--minimum-release-age=7d'" --no-cache--minimum-release-age=7d
refused_update "--skip-release-age-for needs a minimum release age" --no-cache --skip-release-age-for=gradle
refused_update "Invalid --minimum-release-age '7'" --minimum-release-age=7

# Each recipe that installs a JDK takes the JVM flags, with jdk the one name that can apply, and refuses the rest before anything runs.
jdk_flags_of() {
    (
        WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=1 WORKSPACE_SKIP_RELEASE_AGE_FOR=inherited
        parse_jdk_install_flags "$@" 2>&1
        echo "$WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS [$WORKSPACE_SKIP_RELEASE_AGE_FOR]"
    )
}
[ "$(jdk_flags_of)" = "0 []" ]
[ "$(jdk_flags_of --jvm-minimum-release-age=7d --skip-release-age-for=jdk)" = "604800 [jdk]" ]
refused_jdk_install() {
    local expected="$1" output
    shift
    if output=$( (parse_jdk_install_flags "$@") 2>&1 ); then echo "a JDK install accepted: $*" >&2; exit 1; fi
    case "$output" in *"$expected"*) ;; *) echo "refusing '$*' says: $expected; it said: $output" >&2; exit 1 ;; esac
}
refused_jdk_install "--skip-release-age-for: this command installs only JDK builds, named jdk, not 'gradle'" --jvm-minimum-release-age=7d --skip-release-age-for=gradle,jdk
refused_jdk_install "Unknown flag '--minimum-release-age=7d' (supported: --jvm-minimum-release-age=<duration>, --skip-release-age-for=<name>[,<name>…])" --minimum-release-age=7d
refused_jdk_install "--skip-release-age-for needs a minimum release age (--jvm-minimum-release-age=<duration>)" --skip-release-age-for=jdk

# Each of those recipes hands its flags on one word each, as given, to the script that reads them, so the flag a held line names works on the command run.
mkdir -p scripts
printf '#!/usr/bin/env bash\nprintf "[%%s]" "$@"\n' > scripts/workspace.sh
cp scripts/workspace.sh scripts/ensure-workspace-requirements.sh
[ "$(just --justfile justfile update-workspace --no-cache --minimum-release-age=7d --skip-release-age-for=gradle,jdk)" \
    = "[update-workspace][workspace gradle-plugins acme-schema-catalogue swissknife pillar lattice tools examples modulith-example element-service-example][--no-cache][--minimum-release-age=7d][--skip-release-age-for=gradle,jdk]" ]
[ "$(just --justfile justfile update-workspace '--minimum-release-age=7 d')" = "[update-workspace][workspace gradle-plugins acme-schema-catalogue swissknife pillar lattice tools examples modulith-example element-service-example][--minimum-release-age=7 d]" ]
for recipe in install-workspace reinstall-workspace ensure-workspace-requirements update-java-workspace; do
    case "$(just --justfile justfile "$recipe" --jvm-minimum-release-age=7d --skip-release-age-for=jdk)" in
        *"][--jvm-minimum-release-age=7d][--skip-release-age-for=jdk]") ;;
        *) echo "$recipe doesn't hand on its flags" >&2; exit 1 ;;
    esac
done
rm -r scripts

# Only those scripts set the release-age variables: a value in the caller's environment never reaches a recipe, nor does the file of a requirements step's JDK
# lines, which only workspace.sh sets.
printf '\nshow-release-age:\n    echo "[$WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS][$WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS][$WORKSPACE_SKIP_RELEASE_AGE_FOR][$WORKSPACE_JDK_SUMMARY_LINES_FILE]"\n' >> justfile
[ "$(WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS=1 WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=1 WORKSPACE_SKIP_RELEASE_AGE_FOR=gradle WORKSPACE_JDK_SUMMARY_LINES_FILE=/tmp/x just --justfile justfile show-release-age)" = "[][][][]" ]
modules="workspace child"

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
