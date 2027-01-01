#!/usr/bin/env bash
# Checks how an update moves every listed repo to a new JDK version, and puts back what the move wrote when it fails: the real workspace.sh, with each repo's
# recipes, Gradle, Docker Hub, Docker and Adoptium stubbed. The repos are a service (its Java image pin, its .trivyignore) and two libraries, all on JDK 25,
# with JDK 27 to move to.
set -uo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
failures=0
ws="$sandbox/workspace"
log="$sandbox/recipes.log"
modules="workspace svc1 lib2 lib3"
digest25="sha256:$(printf '2%.0s' {1..64})"
digest27="sha256:$(printf '7%.0s' {1..64})"
pin25="example/java:25-jre-x@$digest25"
pin27="example/java:27-jre-x@$digest27"
key="0123456789ABCDEF0123456789ABCDEF01234567"
case "$(uname -m)" in arm64|aarch64) architecture=aarch64 ;; *) architecture=x64 ;; esac

producers="svc1 lib2 lib3"
detection_off="-Dorg.gradle.java.installations.auto-detect=false -Dorg.gradle.daemon.registry.base=$ws/.workspace-run-state/gradle-daemons"

fail() { echo "FAILED: $1" >&2; failures=$(( failures + 1 )); }

fresh() {
    local repo
    rm -rf "$sandbox/workspace" "$sandbox/shims" "$sandbox/served" "$sandbox/gradle-home" && mkdir -p "$ws/scripts" "$ws/policy" "$sandbox/shims" "$sandbox/served"
    cp "$scripts/workspace.sh" "$scripts/jdk-version.sh" "$scripts/jdk-installs.sh" "$scripts/jdk-move.sh" "$scripts/release-age.sh" "$ws/scripts/"
    # The warnings summary lists the problems reports the pipeline kept, which the recipes below leave one of per step.
    printf '#!/usr/bin/env bash\n[ "$1" != summary ] || ls "$WORKSPACE_PROBLEMS_REPORTS_DIR"\n' > "$ws/scripts/build-warnings.sh"
    # The requirements: each call logged; installing a JDK exits with the status in .install-jdk-status, if any; the update's requirements step reports the
    # JDK lines in .requirements-lines, if any, for the update summary.
    printf '#!/usr/bin/env bash\necho "requirements $1 ${3:-}" >> "%s"\n[ "$1" != update ] || [ ! -f "%s/.requirements-lines" ] || cat "%s/.requirements-lines" >> "$WORKSPACE_JDK_SUMMARY_LINES_FILE"\n[ "$1" != install-jdk ] || [ ! -f "%s/.install-jdk-status" ] || exit "$(cat "%s/.install-jdk-status")"\n' "$log" "$ws" "$ws" "$ws" "$ws" > "$ws/scripts/ensure-workspace-requirements.sh"
    printf '%s\n' "$key" > "$ws/policy/jdk-signing-key.txt"
    install 25 && install 27
    : > "$ws/justfile" && : > "$log" && : > "$sandbox/environments.log" && : > "$sandbox/release-ages.log"
    for repo in svc1 lib2 lib3; do
        mkdir -p "$ws/$repo/gradle/wrapper" "$ws/$repo/.recipes" "$ws/$repo/.fail"
        : > "$ws/$repo/justfile"
        printf 'toolchainUrl.MAC_OS.AARCH64=https\\://example/25\ntoolchainVendor=ADOPTIUM\ntoolchainVersion=25\n' > "$ws/$repo/gradle/gradle-daemon-jvm.properties"
        printf 'distributionUrl=https\\://services.gradle.org/distributions/gradle-9.9.4-all.zip\n' > "$ws/$repo/gradle/wrapper/gradle-wrapper.properties"
        # Gradle: updateDaemonJvm writes the daemon file it's asked for; the update summary has nothing to add.
        cat > "$ws/$repo/gradlew" <<'GRADLEW'
#!/usr/bin/env bash
[ ! -f .fail/updateDaemonJvm ] || exit 1
for argument in "$@"; do
    case "$argument" in --jvm-version=*) printf 'toolchainUrl.MAC_OS.AARCH64=https\\://example/%s\ntoolchainVendor=ADOPTIUM\ntoolchainVersion=%s\n' "${argument#*=}" "${argument#*=}" > gradle/gradle-daemon-jvm.properties ;; esac
done
GRADLEW
        chmod +x "$ws/$repo/gradlew"
    done
    printf 'dockerBaseImageRepository=example/java\ndockerBaseImageVariant=jre-x\ndockerBaseImageParam=%s\nother=kept\n' "$pin25" > "$ws/svc1/gradle.properties"
    printf 'CVE-1\nCVE-2\n' > "$ws/svc1/.trivyignore"
    mkdir -p "$ws/svc1/security-scan" && : > "$ws/svc1/security-scan/build.gradle.kts"
    for repo in svc1 lib2 lib3; do
        git -C "$ws/$repo" init -q && git -C "$ws/$repo" add gradle gradle.properties .trivyignore 2>/dev/null
        git -C "$ws/$repo" add gradle && git -C "$ws/$repo" -c user.name=fixture -c user.email=fixture@example.invalid commit -q -m fixture
    done
    echo "an uncommitted edit" > "$ws/svc1/notes.txt"
    # The service's build reports CVE-1 as no longer found, so the update removes it from .trivyignore; its update step logs .trivyignore as it finds it.
    cat > "$ws/svc1/.recipes/build" <<'RECIPE'
#!/usr/bin/env bash
mkdir -p security-scan/build/security-scan
echo CVE-1 > security-scan/build/security-scan/stale-accepted-vulnerabilities.txt
printf '%s' "$WORKSPACE_SCAN_RUN" > security-scan/build/security-scan/stale-accepted-vulnerabilities.txt.run
RECIPE
    printf '#!/usr/bin/env bash\necho "svc1 trivyignore $(tr "\\n" " " < .trivyignore)" >> "%s"\n' "$log" > "$ws/svc1/.recipes/update-all"
    chmod +x "$ws/svc1/.recipes/"*
    mkdir -p "$sandbox/gradle-home/wrapper/dists/gradle-9.9.4-all/x/gradle-9.9.4/docs/userguide"
    printf '**Java Compatibility**\n\n| Java version | Support for toolchains | Support for running Gradle |\n| --- | --- | --- |\n| 25 | 9.1.0 | 9.1.0 and after |\n| 27 | 9.8.0 | 9.8.0 and after |\n' > "$sandbox/gradle-home/wrapper/dists/gradle-9.9.4-all/x/gradle-9.9.4/docs/userguide/compatibility.md"
    stubs
}

stubs() {
    # just: lists every recipe, and runs one in a repo, logging the repo, the recipe and the repo's JDK version as it runs; .fail/<recipe> names the JDK
    # version the recipe fails on, or `any`.
    cat > "$sandbox/shims/just" <<SHIM
#!/usr/bin/env bash
if [ "\$3" = --summary ]; then echo "pull update-all update-internal-dependencies build rebuild publish cleanup"; exit 0; fi
recipe="\$3"
version=\$(sed -n 's/^toolchainVersion=//p' gradle/gradle-daemon-jvm.properties 2>/dev/null)
echo "\$(basename "\$PWD") \$recipe \${version:-none}" >> "$log"
echo "\$(basename "\$PWD") \$recipe \${version:-none} \${JAVA_HOME:-none} \${GRADLE_OPTS:-none} \$(env | grep -c '^ORG_GRADLE_PROJECT_org.gradle.java.installations.auto-detect=false\$')" >> "$sandbox/environments.log"
echo "\$(basename "\$PWD") \$recipe [\${WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS-unset}][\${WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS-unset}][\${WORKSPACE_SKIP_RELEASE_AGE_FOR-unset}]" >> "$sandbox/release-ages.log"
[ -z "\${WORKSPACE_PROBLEMS_REPORTS_DIR:-}" ] || touch "\$WORKSPACE_PROBLEMS_REPORTS_DIR/report-of-\$(basename "\$PWD")-\$recipe-on-\${version:-none}"
if [ -f ".fail/\$recipe" ] && { [ "\$(cat ".fail/\$recipe")" = any ] || [ "\$(cat ".fail/\$recipe")" = "\$version" ]; }; then echo "\$recipe failed"; exit 1; fi
if [ -x ".recipes/\$recipe" ]; then exec ".recipes/\$recipe"; fi
SHIM
    # script: runs the command it's given, as the real one would, without a login shell.
    printf '#!/usr/bin/env bash\nexec bash -c "$5"\n' > "$sandbox/shims/script"
    cat > "$sandbox/shims/docker" <<SHIM
#!/usr/bin/env bash
case "\$*" in
    "buildx imagetools inspect example/java:25-jre-x "*) echo "$digest25" ;;
    "buildx imagetools inspect example/java:27-jre-x "*) echo "$digest27" ;;
    "buildx imagetools inspect "*) exit 1 ;;
esac
SHIM
    printf '{"token":"t"}' > "$sandbox/served/token.json"
    printf '{"tags":["25-jre-x","27-jre-x","27-other"]}' > "$sandbox/served/tags.json"
    printf '{"digest":"%s","tag_last_pushed":"2026-01-01T00:00:00.000Z"}' "$digest25" > "$sandbox/served/tag-25.json"
    printf '{"digest":"%s","tag_last_pushed":"2026-01-01T00:00:00.000Z"}' "$digest27" > "$sandbox/served/tag-27.json"
    printf '{"available_releases":[25,27]}' > "$sandbox/served/available.json"
    first_ga_link="https://github.com/adoptium/temurin27-binaries/releases/download/jdk-27%2B35/OpenJDK27U-jdk_${architecture}_mac_hotspot_27_35.tar.gz"
    printf '[{"release_name":"jdk-27+35","binaries":[{"updated_at":"2026-09-22T15:23:45Z","package":{"link":"%s","signature_link":"%s.sig"}}]}]' "$first_ga_link" "$first_ga_link" > "$sandbox/served/first-ga.json"
    cat > "$sandbox/shims/curl" <<SHIM
#!/usr/bin/env bash
for url in "\$@"; do :; done
case "\$url" in
    *auth.docker.io/token*) cat "$sandbox/served/token.json" ;;
    */tags/list*) cat "$sandbox/served/tags.json" ;;
    */tags/25-jre-x) cat "$sandbox/served/tag-25.json" ;;
    */tags/27-jre-x) cat "$sandbox/served/tag-27.json" ;;
    */info/available_releases) cat "$sandbox/served/available.json" ;;
    */assets/feature_releases/27/ga*) cat "$sandbox/served/first-ga.json" ;;
    *) exit 22 ;;
esac
SHIM
    chmod +x "$sandbox/shims/"*
}

# A verified install of a JDK major, as the installer leaves it: its folder and its marker, naming the pinned key.
install() {
    local folder="$sandbox/Library/Java/JavaVirtualMachines/temurin-$1.0.1+1.jdk"

    mkdir -p "$folder/Contents/Home/bin" "$ws/.workspace-run-state/jdk-installs"
    printf '#!/bin/sh\n' > "$folder/Contents/Home/bin/java" && chmod +x "$folder/Contents/Home/bin/java"
    printf 'release=jdk-%s.0.1+1\nmajor=%s\npath=%s\nsigning-key=%s\n' "$1" "$1" "$folder" "$key" > "$ws/.workspace-run-state/jdk-installs/jdk-$1.0.1+1.marker"
}
home_of() { printf '%s\n' "$sandbox/Library/Java/JavaVirtualMachines/temurin-$1.0.1+1.jdk/Contents/Home"; }

run() {
    output=$( cd "$ws" && GRADLE_OPTS= HOME="$sandbox" GRADLE_USER_HOME="$sandbox/gradle-home" PATH="$sandbox/shims:$PATH" WORKSPACE_PRODUCERS="$producers" bash scripts/workspace.sh execute "$modules" "$@" 2>&1 )
    exit_code=$?
}

daemon_versions() { for repo in svc1 lib2 lib3; do sed -n 's/^toolchainVersion=//p' "$ws/$repo/gradle/gradle-daemon-jvm.properties"; done | tr '\n' ' '; }
pin() { sed -n 's/^dockerBaseImageParam=//p' "$ws/svc1/gradle.properties"; }
logged() { grep -qx "$1" "$log"; }

# Every repo moves to the candidate before its update step, so a consumer's update already runs on it; the move then commits.
fresh; run update build
[ "$exit_code" -eq 0 ] || fail "a move that builds everywhere passes: $output"
logged "requirements install-jdk 27" || fail "the candidate's JDK is installed: $(cat "$log")"
logged "svc1 update-all 27" && logged "lib2 update-all 27" && logged "lib3 update-all 27" || fail "each repo's update runs on the candidate: $(cat "$log")"
[ "$(daemon_versions)" = "27 27 27 " ] || fail "every repo ends on the candidate: $(daemon_versions)"
[ "$(pin)" = "$pin27" ] || fail "the service pins an image on the candidate: $(pin)"
[ ! -e "$ws/.workspace-run-state/jdk-move" ] || fail "a committed move leaves no backups"
grep -q 'example/27' "$ws/svc1/gradle/gradle-daemon-jvm.properties" || fail "the daemon file Gradle wrote for the candidate is the one each repo takes"
grep -qx "lib2 update-all 27 $(home_of 27) $detection_off 1" "$sandbox/environments.log" || fail "a recipe runs on the verified install of its repo's JDK version, with detection of other JDKs off and a daemon registry of the workspace's own: $(cat "$sandbox/environments.log")"
case "$output" in *"Every listed repo moved from JDK 25 to JDK 27"*) ;; *) fail "the move commits once the module loop finishes: $output" ;; esac

# Before the move commits, each repo's processes run on its own JDK version: a repo not moved yet stays on the current one.
fresh; echo any > "$ws/lib3/.fail/update-all"; run update build
grep -qx "lib2 build 25 $(home_of 25) $detection_off 1" "$sandbox/environments.log" || fail "the rerun runs on the current JDK version's install: $(cat "$sandbox/environments.log")"

# A candidate Gradle can't write a daemon file for is held back, and the run carries on, with every repo on the current JDK version.
fresh; touch "$ws/svc1/.fail/updateDaemonJvm"; run update build
[ "$exit_code" -eq 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a candidate that can't be prepared leaves every repo where it is: $exit_code $(daemon_versions)"
case "$output" in *"Holding back JDK 27: Gradle couldn't write its daemon file in svc1 (updateDaemonJvm"*) ;; *) fail "a candidate Gradle can't write a daemon file for is held back, naming the step: $output" ;; esac
[ ! -e "$ws/.workspace-run-state/jdk-move" ] || fail "a candidate that can't be prepared leaves no backups"

# A candidate whose JDK can't be installed is held back, saying so; one whose JDK fails verification stops the run.
fresh; echo 1 > "$ws/.install-jdk-status"; run update build
[ "$exit_code" -eq 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a candidate that can't be installed leaves every repo where it is: $exit_code"
case "$output" in *"Holding back JDK 27: its JDK couldn't be installed"*) ;; *) fail "a candidate that can't be installed is held back, saying so: $output" ;; esac
fresh; echo 3 > "$ws/.install-jdk-status"; run update build
[ "$exit_code" -ne 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a candidate failing verification stops the run: $exit_code"
case "$output" in *"JDK 27 failed verification"*"no routine hold"*) ;; *) fail "a verification failure says why the run stops: $output" ;; esac

# A repo whose daemon file has uncommitted changes holds the move back.
fresh; echo "# an edit" >> "$ws/lib2/gradle/gradle-daemon-jvm.properties"; run update build
[ "$exit_code" -eq 0 ] && [ "$(sed -n 's/^toolchainVersion=//p' "$ws/svc1/gradle/gradle-daemon-jvm.properties")" = 25 ] || fail "an uncommitted daemon file leaves every repo where it is"
grep -qx '# an edit' "$ws/lib2/gradle/gradle-daemon-jvm.properties" || fail "the uncommitted change stays"
case "$output" in *"Holding back JDK 27: the daemon file has uncommitted changes in lib2"*) ;; *) fail "an uncommitted daemon file is named: $output" ;; esac

# A second update while one runs refuses, touching nothing; a lock its owner left behind is taken over.
fresh; mkdir -p "$ws/.workspace-run-state" && ln -s "$$" "$ws/.workspace-run-state/update.lock"; run update build
[ "$exit_code" -ne 0 ] && ! logged "requirements update " || fail "a second update refuses before anything else"
case "$output" in *"The lock $ws/.workspace-run-state/update.lock is held by process $$, which is still running"*"Another \`just update-workspace\` is running"*) ;; *) fail "the running update and its lock are named: $output" ;; esac
rm "$ws/.workspace-run-state/update.lock" && ln -s 999999 "$ws/.workspace-run-state/update.lock" && ln -s "$$" "$ws/.workspace-run-state/update.lock.takeover"; run update build
[ "$exit_code" -ne 0 ] && [ "$(readlink "$ws/.workspace-run-state/update.lock")" = 999999 ] || fail "a lock another run is taking over is refused, left as it is: $exit_code"
case "$output" in *"Another process is taking over the lock $ws/.workspace-run-state/update.lock"*"delete $ws/.workspace-run-state/update.lock.takeover"*) ;; *) fail "a takeover under way is named, with its guard: $output" ;; esac
rm "$ws/.workspace-run-state/update.lock.takeover"; run update build
[ "$exit_code" -eq 0 ] && [ ! -e "$ws/.workspace-run-state/update.lock" ] || fail "a lock left by an exited update is taken over, and dropped at the end: $exit_code"

# Cleanup deletes the workspace's Gradle daemon logs older than fourteen days, and nothing else.
fresh; mkdir -p "$ws/.workspace-run-state/gradle-daemons/9.9.4"
touch -t 202601010000 "$ws/.workspace-run-state/gradle-daemons/9.9.4/daemon-1.out.log" "$ws/.workspace-run-state/gradle-daemons/9.9.4/registry.bin"
touch "$ws/.workspace-run-state/gradle-daemons/9.9.4/daemon-2.out.log"
run cleanup
[ "$exit_code" -eq 0 ] && [ ! -e "$ws/.workspace-run-state/gradle-daemons/9.9.4/daemon-1.out.log" ] || fail "cleanup deletes old daemon logs: $exit_code $output"
[ -e "$ws/.workspace-run-state/gradle-daemons/9.9.4/daemon-2.out.log" ] && [ -e "$ws/.workspace-run-state/gradle-daemons/9.9.4/registry.bin" ] || fail "cleanup keeps recent logs and the registry"

# A run without both an update and a build moves nothing.
fresh; run update
[ "$(daemon_versions)" = "25 25 25 " ] && ! logged "requirements install-jdk 27" || fail "an update without a build moves nothing: $(daemon_versions)"
fresh; run build
[ "$(daemon_versions)" = "25 25 25 " ] || fail "a build without an update moves nothing: $(daemon_versions)"

# A build failing on the candidate in the second repo puts back every daemon file, the image pin and the .trivyignore entry the run deleted, leaves other
# edits alone, and runs again on the current JDK version, which passes.
fresh; echo 27 > "$ws/lib2/.fail/build"; run update build
[ "$exit_code" -eq 0 ] || fail "the run passes on the current JDK version after the candidate fails: $output"
[ "$(daemon_versions)" = "25 25 25 " ] || fail "every daemon file is put back: $(daemon_versions)"
[ "$(pin)" = "$pin25" ] || fail "the image pin is put back: $(pin)"
case "$output" in *"Put back dockerBaseImageParam in gradle.properties in svc1"*) ;; *) fail "the image pin's restore is reported: $output" ;; esac
case "$output" in *"Put back .trivyignore in svc1"*) ;; *) fail "the .trivyignore restore is reported: $output" ;; esac
[ "$(grep -c 'svc1 trivyignore CVE-1 CVE-2' "$log")" -eq 2 ] || fail "the rerun finds the deleted .trivyignore entry back: $(cat "$log")"
grep -qx 'other=kept' "$ws/svc1/gradle.properties" || fail "the rest of gradle.properties is untouched"
[ "$(cat "$ws/svc1/notes.txt")" = "an uncommitted edit" ] || fail "an unrelated uncommitted edit survives"
logged "lib2 build 25" && logged "lib3 build 25" || fail "the rerun builds on the current JDK version: $(cat "$log")"
case "$output" in *"HELD BACK"*"Holding back JDK 27: the build failed on it in lib2"*"jdk 27 YYYY-MM-DD reason"*) ;; *) fail "the summary holds the candidate back, saying how to stop retrying: $output" ;; esac
case "$output" in *"WARNINGS"*"report-of-lib2-build-on-25"*) ;; *) fail "the warnings summary covers the pass that counts: $output" ;; esac
case "$output" in *"report-of-lib2-build-on-27"*) fail "the warnings summary drops the failed pass's reports" ;; esac
[ ! -e "$ws/.workspace-run-state/jdk-move" ] || fail "a put-back move leaves no backups"

# A second failure exits non-zero, with every repo back on the current JDK version.
fresh; echo any > "$ws/lib2/.fail/build"; run update build
[ "$exit_code" -ne 0 ] || fail "a second failure fails the run"
[ "$(daemon_versions)" = "25 25 25 " ] && [ ! -e "$ws/.workspace-run-state/jdk-move" ] || fail "a second failure leaves every repo on the current JDK version: $(daemon_versions)"

# A failed update step on the candidate, like a failed build, puts every repo back and runs again on the current JDK version, naming the step.
fresh; echo 27 > "$ws/lib2/.fail/update-all"; run update build
[ "$exit_code" -eq 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] && [ "$(pin)" = "$pin25" ] || fail "a failed update step puts every repo back and the rerun passes: $exit_code $(daemon_versions) $(pin)"
case "$output" in *"Holding back JDK 27: the update step failed on it in lib2"*) ;; *) fail "the hold names the update step: $output" ;; esac

# A failed publish or licence audit with the candidate in flight exits, putting back what the move wrote, naming the hold to add, and saying to publish
# again; so does one in the last repo, after its build, as the move commits only when the module loop finishes.
fresh; echo 27 > "$ws/lib2/.fail/publish"; run update build publish
[ "$exit_code" -ne 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a failed publish puts every repo back: $exit_code $(daemon_versions)"
case "$output" in *"add \`jdk 27 YYYY-MM-DD reason\`"*"run \`just build-workspace\` to publish them again on JDK 25"*) ;; *) fail "a failed publish names the hold and says to publish again: $output" ;; esac
fresh; echo 27 > "$ws/lib3/.fail/publish"; run update build publish
[ "$exit_code" -ne 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a failed publish in the last repo puts every repo back: $exit_code $(daemon_versions)"
fresh; producers="lib3"; echo 27 > "$ws/lib2/.fail/publish"; run update build publish; producers="svc1 lib2 lib3"
[ "$exit_code" -ne 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a failed publish of a repo that isn't a producer puts every repo back: $exit_code"
case "$output" in *"build-workspace"*) fail "only a producer published on the candidate asks to publish again: $output" ;; esac

# A repo whose verified JDK can't be found when its update summary is collected fails the run, saying so, rather than showing an empty summary.
fresh; printf '#!/usr/bin/env bash\nrm %s/.workspace-run-state/jdk-installs/jdk-25.0.1+1.marker\n' "$ws" > "$ws/lib2/.recipes/update-all" && chmod +x "$ws/lib2/.recipes/update-all"; run update
[ "$exit_code" -ne 0 ] || fail "a summary that can't run on its JDK fails the run"
case "$output" in *"No verified install of JDK 25"*"Couldn't collect the update summary of lib2 on its JDK version"*) ;; *) fail "a summary that can't run on its JDK is reported: $output" ;; esac
fresh; mkdir -p "$ws/tools/gradle" && cp "$ws/lib2/gradle/gradle-daemon-jvm.properties" "$ws/tools/gradle/" && printf '#!/usr/bin/env bash\nexit 1\n' > "$ws/tools/gradlew" && chmod +x "$ws/tools/gradlew"; run update build license-audit
[ "$exit_code" -ne 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a failed licence audit puts every repo back: $exit_code $(daemon_versions)"

# Adoptium publishing JDK 27's first GA build two days ago.
young_first_ga() {
    printf '[{"release_name":"jdk-27+35","binaries":[{"updated_at":"%s","package":{"link":"%s","signature_link":"%s.sig"}}]}]' \
        "$(jq -rn --argjson seconds "$(( $(date -u +%s) - 2 * 24 * 60 * 60 ))" '$seconds | todate')" "$first_ga_link" "$first_ga_link" > "$sandbox/served/first-ga.json"
}
week=$(( 7 * 24 * 60 * 60 ))

# Under a JVM minimum release age, --skip-release-age-for=jdk lets a major whose first GA build is young move, and the summary says so. When the build then
# fails on it, the hold names the failure with no word of the name, which couldn't help, and the run picks no second candidate. A name that let nothing in
# is listed under Held back, in a group of its own.
fresh; young_first_ga; echo 27 > "$ws/lib2/.fail/build"
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$week WORKSPACE_SKIP_RELEASE_AGE_FOR=example/java,jdk run update build
[ "$exit_code" -eq 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a failed move the name let in puts every repo back, and the rerun passes: $exit_code $(daemon_versions)"
case "$output" in *"OTHER UPDATES"*"▸ workspace"*"Allowing JDK build jdk-27+35 before its minimum release age: --skip-release-age-for=jdk"*"HELD BACK"*) ;; *) fail "the build the name let in is in the summary: $output" ;; esac
failed_hold=$(printf '%s\n' "$output" | grep '║    Holding back JDK 27: the build failed on it in lib2')
[ -n "$failed_hold" ] || fail "the failed move is held back: $output"
case "$failed_hold" in *"take it now"*) fail "a move held back for a failure says nothing of the name: $failed_hold" ;; esac
[ "$(grep -c '^requirements install-jdk' "$log")" -eq 1 ] && [ "$(printf '%s\n' "$output" | grep -c 'Preparing the move to JDK')" -eq 1 ] || fail "a failed move picks no second candidate: $(cat "$log")"
case "$output" in *"HELD BACK"*"▸ --skip-release-age-for"*"║    --skip-release-age-for=example/java changed nothing: no update step held it back for its minimum release age in this run"*"UNCHANGED"*) ;; *) fail "a name that let nothing in is listed in its own group: $output" ;; esac
case "$output" in *"--skip-release-age-for=jdk changed nothing"*) fail "a name that let something in isn't listed as changing nothing: $output" ;; esac

# A failed move's rerun finds the releases the names let in on the first pass already current, so its update lets nothing in: the summary still shows them, and
# neither name is reported as changing nothing.
fresh; echo 27 > "$ws/lib2/.fail/build"
cat >> "$ws/svc1/.recipes/update-all" <<'RECIPE'
if [ ! -f .first-pass-done ]; then
    touch .first-pass-done
    echo "Allowing org.example:library 2.0.0 before its minimum release age: --skip-release-age-for=org.example:library"
    echo "  Allowing container image pulsar 5.0.4 before its minimum release age: --skip-release-age-for=pulsar"
fi
RECIPE
WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS=$week WORKSPACE_SKIP_RELEASE_AGE_FOR=org.example:library,pulsar run update build
[ "$exit_code" -eq 0 ] && [ "$(grep -c '^svc1 update-all' "$log")" -eq 2 ] || fail "the failed move reruns every update: $exit_code $(cat "$log")"
case "$output" in *"OTHER UPDATES"*"▸ svc1"*"║    Allowing org.example:library 2.0.0 before its minimum release age: --skip-release-age-for=org.example:library"*"║    Allowing container image pulsar 5.0.4 before its minimum release age: --skip-release-age-for=pulsar"*"HELD BACK"*) ;; *) fail "the releases the names let in on the first pass stay in the summary: $output" ;; esac
case "$output" in *"changed nothing"*) fail "a name that let something in on the first pass isn't reported as changing nothing: $output" ;; esac

# A failed move puts back the candidate's Java image pins, so the digest a name let in for it isn't reported as let in, and the name changed nothing: here the service
# pins the candidate's digest in its update, then its build fails on the candidate.
fresh; young_first_ga; echo 27 > "$ws/svc1/.fail/build"
printf '{"digest":"%s","tag_last_pushed":"%s"}' "$digest27" "$(jq -rn --argjson seconds "$(( $(date -u +%s) - 24 * 60 * 60 ))" '$seconds | todate')" > "$sandbox/served/tag-27.json"
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$week WORKSPACE_SKIP_RELEASE_AGE_FOR=example/java,jdk run update build
[ "$exit_code" -eq 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a failed move the names let in puts every repo back: $exit_code $(daemon_versions)"
case "$output" in *"║    Allowing Java image example/java:27-"*) fail "the candidate's digest put back with the move isn't reported as let in: $output" ;; esac
case "$output" in *"║    --skip-release-age-for=example/java changed nothing"*) ;; *) fail "a name whose digest was put back with the move changed nothing: $output" ;; esac

# Each recipe gets the run's release-age variables on its own command, so a login shell's profile setting them again changes nothing.
fresh; printf '#!/usr/bin/env bash\nexport WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS=1 WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=1 WORKSPACE_SKIP_RELEASE_AGE_FOR=profile\nexec bash -c "$5"\n' > "$sandbox/shims/script"
WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS=$week WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=0 WORKSPACE_SKIP_RELEASE_AGE_FOR=jdk run update build
grep -qx "lib2 update-all \[$week\]\[0\]\[jdk\]" "$sandbox/release-ages.log" && grep -qx "workspace update-all \[$week\]\[0\]\[jdk\]" "$sandbox/release-ages.log" \
    || fail "a recipe gets the run's release-age variables whatever the profile sets: $(cat "$sandbox/release-ages.log")"

# A major whose first GA build is young, and whose service's digest of its image is young too, is held for both, and the line names the one flag that takes
# them all now.
fresh; young_first_ga
printf '{"digest":"%s","tag_last_pushed":"%s"}' "$digest27" "$(jq -rn --argjson seconds "$(( $(date -u +%s) - 24 * 60 * 60 ))" '$seconds | todate')" > "$sandbox/served/tag-27.json"
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$week run update build
[ "$(daemon_versions)" = "25 25 25 " ] || fail "a young major with a young digest doesn't move: $(daemon_versions)"
printf '%s\n' "$output" | grep -Eq '^Holding back JDK 27: its first GA build, jdk-27\+35, is too young: until .* UTC \(published .*; minimum release age 7d\); svc1 has no example/java:27-jre-x digest it may pin until .* UTC \(first carried .*; minimum release age 7d\); to take it now, add --skip-release-age-for=jdk,example/java$' \
    || fail "a young major with a young digest names every flag that takes it: $output"
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$week WORKSPACE_SKIP_RELEASE_AGE_FOR=example/java,jdk run update build
[ "$exit_code" -eq 0 ] && [ "$(daemon_versions)" = "27 27 27 " ] && [ "$(pin)" = "$pin27" ] || fail "the flag the line names moves the major: $exit_code $(daemon_versions) $(pin)"

# A major with no image tag for a service is held back for that, whatever the names: the tag is checked before the first GA build's age, so the hold never
# suggests a name that couldn't move the major.
fresh; young_first_ga; printf '{"tags":["25-jre-x","27-other"]}' > "$sandbox/served/tags.json"
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$week run update build
[ "$exit_code" -eq 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a major with no image tag doesn't move: $exit_code $(daemon_versions)"
case "$output" in *"Holding back JDK 27: Docker Hub has no example/java:27-jre-x image for svc1"*) ;; *) fail "a major with no image tag is held back for it: $output" ;; esac
case "$output" in *"take it now"*) fail "a major with no image tag suggests no name: $output" ;; esac
fresh; young_first_ga; printf '{"tags":["25-jre-x","27-other"]}' > "$sandbox/served/tags.json"
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$week WORKSPACE_SKIP_RELEASE_AGE_FOR=jdk run update build
[ "$(daemon_versions)" = "25 25 25 " ] || fail "the name doesn't move a major with no image tag: $(daemon_versions)"
case "$output" in *"Allowing JDK build"*) fail "a major with no image tag lets no build in early: $output" ;; esac

# A malformed Java image override fails the update before anything runs, rather than reading as a Java image whose digests can't be read.
fresh; printf 'image example/java:27-jre-x not-a-digest 2999-01-01 reason\n' > "$ws/policy/release-age-overrides.txt"; run update build
[ "$exit_code" -ne 0 ] && ! logged "requirements update " || fail "a malformed override stops the update before anything runs: $exit_code $(cat "$log")"
case "$output" in *"Malformed line in $ws/policy/release-age-overrides.txt"*) ;; *) fail "a malformed override is named: $output" ;; esac
case "$output" in *"can't be read"*) fail "a malformed override isn't reported as digests that can't be read: $output" ;; esac

# The update keeps the JDK lines its requirements step reports for the summary, which the run starts before that step, so none is dropped.
fresh; printf 'Holding back JDK build jdk-25.0.3+1 until later\n' > "$ws/.requirements-lines"; run update build
case "$output" in *"HELD BACK"*"▸ workspace"*"║    Holding back JDK build jdk-25.0.3+1 until later"*) ;; *) fail "the requirements step's JDK lines reach the summary: $output" ;; esac

# After a kill mid-move, the next update puts back what the move wrote before anything else, and reports it.
fresh
(
    workspace_root="$ws"
    source <(sed -n '/^property_value()/,/^}/p; /^set_property_value()/,/^}/p' "$scripts/workspace.sh")
    source "$scripts/jdk-version.sh" && source "$scripts/jdk-move.sh"
    mkdir -p "$jdk_move_dir" && sed 's/25/27/' "$ws/svc1/gradle/gradle-daemon-jvm.properties" > "$jdk_candidate_daemon_file"
    move_repo_to_jdk_candidate svc1
)
run update
case "$output" in *"Put back gradle/gradle-daemon-jvm.properties in svc1"*) ;; *) fail "the recovery is reported: $output" ;; esac
logged "svc1 update-all 25" || fail "the recovery happens before the update: $(cat "$log")"
[ ! -e "$ws/.workspace-run-state/jdk-move" ] || fail "the recovery leaves no backups"

# Putting back, entry by entry.
fresh
workspace_root="$ws"
source <(sed -n '/^property_value()/,/^}/p; /^set_property_value()/,/^}/p' "$scripts/workspace.sh")
source "$scripts/jdk-version.sh" && source "$scripts/jdk-move.sh"
daemon_file="$ws/svc1/gradle/gradle-daemon-jvm.properties"
original=$(cat "$daemon_file")
mkdir -p "$jdk_move_dir" && sed 's/25/27/' "$daemon_file" > "$jdk_candidate_daemon_file"

# A file someone changed since the run wrote it is left alone, its original kept and named, and reported with what to do.
move_repo_to_jdk_candidate svc1 && echo "toolchainVersion=26" > "$daemon_file"
report=$(restore_jdk_move_entries 2>&1)
[ "$(cat "$daemon_file")" = "toolchainVersion=26" ] || fail "a file changed since the run wrote it is left alone"
kept="$ws/.workspace-run-state/jdk-move-originals/svc1/gradle_gradle-daemon-jvm_properties.original"
case "$report" in *"gradle/gradle-daemon-jvm.properties in svc1 changed since the update wrote it; left as is. Its original is kept in $kept. Fix $daemon_file by hand"*) ;; *) fail "a file left alone is reported, naming its kept original, saying to fix it by hand: $report" ;; esac
[ "$(cat "$kept")" = "$original" ] || fail "the original of a file left alone is kept"

# A later run leaving the same file alone again keeps the earlier original as it is, and keeps its own beside it, named.
printf '%s\n' "$original" > "$daemon_file" && echo "an earlier original" > "$kept" && mkdir -p "$jdk_move_dir" && sed 's/25/27/' "$daemon_file" > "$jdk_candidate_daemon_file"
move_repo_to_jdk_candidate svc1 && echo "toolchainVersion=26" > "$daemon_file"
report=$(restore_jdk_move_entries 2>&1)
[ "$(cat "$kept")" = "an earlier original" ] || fail "an original kept earlier isn't overwritten"
second_kept=$(ls "$ws/.workspace-run-state/jdk-move-originals/svc1/"gradle_gradle-daemon-jvm_properties.*.original 2>/dev/null | head -n 1)
[ -n "$second_kept" ] && [ "$(cat "$second_kept")" = "$original" ] || fail "a later run keeps its own original beside the earlier one"
case "$report" in *"Its original is kept in $second_kept."*) ;; *) fail "a later run names where it kept its original: $report" ;; esac
printf '%s\n' "$original" > "$daemon_file"

# A file already holding its original needs nothing; a second write in one move still puts back what the repo held before it.
printf '%s\n' "$original" > "$daemon_file" && mkdir -p "$jdk_move_dir" && sed 's/25/27/' "$daemon_file" > "$jdk_candidate_daemon_file"
move_repo_to_jdk_candidate svc1 && sed -i '' 's/27/28/' "$jdk_candidate_daemon_file" && move_repo_to_jdk_candidate svc1
restore_jdk_move_entries >/dev/null 2>&1
[ "$(cat "$daemon_file")" = "$original" ] || fail "a second write still puts back the original"

# A half-written entry (a temporary file left without its rename) is ignored.
mkdir -p "$jdk_move_dir/svc1" && echo partial > "$jdk_move_dir/svc1/.entry.AbC123"
if jdk_move_entries_exist; then fail "a half-written entry doesn't count as a backup"; fi
restore_jdk_move_entries >/dev/null 2>&1
[ "$(cat "$daemon_file")" = "$original" ] || fail "a half-written entry changes nothing"

# A kill while Gradle writes the candidate's daemon file leaves an entry that puts the repo's file back if it names the candidate, and leaves it alone if it
# names anything else.
mkdir -p "$jdk_move_dir"
write_jdk_move_entry svc1 "$daemon_jvm_properties_path" "" "$written_by_gradle:27" "$daemon_file"
echo "toolchainVersion=27" > "$daemon_file"
restore_jdk_move_entries >/dev/null 2>&1
[ "$(cat "$daemon_file")" = "$original" ] || fail "a kill while Gradle writes puts back a file naming the candidate"
mkdir -p "$jdk_move_dir"
write_jdk_move_entry svc1 "$daemon_jvm_properties_path" "" "$written_by_gradle:27" "$daemon_file"
echo "toolchainVersion=26" > "$daemon_file"
restore_jdk_move_entries >/dev/null 2>&1
[ "$(cat "$daemon_file")" = "toolchainVersion=26" ] || fail "a kill while Gradle writes leaves alone a file naming something else"

if [ "$failures" -gt 0 ]; then
    echo "jdk-move.sh: $failures check(s) failed" >&2
    exit 1
fi
echo "jdk-move.sh: all checks passed"
