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

fail() { echo "FAILED: $1" >&2; failures=$(( failures + 1 )); }

fresh() {
    local repo
    rm -rf "$sandbox/workspace" "$sandbox/shims" "$sandbox/served" "$sandbox/gradle-home" && mkdir -p "$ws/scripts" "$ws/policy" "$sandbox/shims" "$sandbox/served"
    cp "$scripts/workspace.sh" "$scripts/jdk-version.sh" "$scripts/jdk-move.sh" "$ws/scripts/"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$ws/scripts/build-warnings.sh"
    printf '#!/usr/bin/env bash\necho "requirements $1 ${3:-}" >> "%s"\n' "$log" > "$ws/scripts/ensure-workspace-requirements.sh"
    : > "$ws/justfile" && : > "$log"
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
    printf '[{"release_name":"jdk-27+35","binaries":[{"updated_at":"2026-09-22T15:23:45Z","package":{"link":"https://github.com/adoptium/temurin27-binaries/releases/download/x/a.tar.gz","signature_link":"https://github.com/adoptium/temurin27-binaries/releases/download/x/a.tar.gz.sig"}}]}]' > "$sandbox/served/first-ga.json"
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

run() {
    output=$( cd "$ws" && HOME="$sandbox" GRADLE_USER_HOME="$sandbox/gradle-home" PATH="$sandbox/shims:$PATH" WORKSPACE_PRODUCERS="svc1 lib2 lib3" bash scripts/workspace.sh execute "$modules" "$@" 2>&1 )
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

# A candidate Gradle can't write a daemon file for is held back, and the run carries on, with every repo on the current JDK version.
fresh; touch "$ws/svc1/.fail/updateDaemonJvm"; run update build
[ "$exit_code" -eq 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a candidate that can't be prepared leaves every repo where it is: $exit_code $(daemon_versions)"
case "$output" in *"Holding back JDK 27: it couldn't be installed, or Gradle couldn't write its daemon file in svc1"*) ;; *) fail "a candidate that can't be prepared is held back: $output" ;; esac
[ ! -e "$ws/.workspace-run-state/jdk-move" ] || fail "a candidate that can't be prepared leaves no backups"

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
[ ! -e "$ws/.workspace-run-state/jdk-move" ] || fail "a put-back move leaves no backups"

# A second failure exits non-zero, with every repo back on the current JDK version.
fresh; echo any > "$ws/lib2/.fail/build"; run update build
[ "$exit_code" -ne 0 ] || fail "a second failure fails the run"
[ "$(daemon_versions)" = "25 25 25 " ] && [ ! -e "$ws/.workspace-run-state/jdk-move" ] || fail "a second failure leaves every repo on the current JDK version: $(daemon_versions)"

# A failed update step, publish or licence audit with the candidate in flight exits, putting back what the move wrote.
fresh; echo 27 > "$ws/lib2/.fail/update-all"; run update build
[ "$exit_code" -ne 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] && [ "$(pin)" = "$pin25" ] || fail "a failed update step puts every repo back: $exit_code $(daemon_versions) $(pin)"
fresh; echo 27 > "$ws/lib2/.fail/publish"; run update build publish
[ "$exit_code" -ne 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a failed publish puts every repo back: $exit_code $(daemon_versions)"
fresh; mkdir -p "$ws/tools" && printf '#!/usr/bin/env bash\nexit 1\n' > "$ws/tools/gradlew" && chmod +x "$ws/tools/gradlew"; run update build license-audit
[ "$exit_code" -ne 0 ] && [ "$(daemon_versions)" = "25 25 25 " ] || fail "a failed licence audit puts every repo back: $exit_code $(daemon_versions)"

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

# A file someone changed since the run wrote it is left alone, and reported with what to do.
move_repo_to_jdk_candidate svc1 && echo "toolchainVersion=26" > "$daemon_file"
report=$(restore_jdk_move_entries 2>&1)
[ "$(cat "$daemon_file")" = "toolchainVersion=26" ] || fail "a file changed since the run wrote it is left alone"
case "$report" in *"gradle/gradle-daemon-jvm.properties in svc1 changed since the update wrote it; left as is. Fix $daemon_file by hand"*) ;; *) fail "a file left alone is reported, saying to fix it by hand: $report" ;; esac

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

# A kill while Gradle writes the candidate's daemon file leaves an entry that puts the repo's file back.
mkdir -p "$jdk_move_dir"
write_jdk_move_entry svc1 "$daemon_jvm_properties_path" "" "$written_by_gradle" "$daemon_file"
echo "toolchainVersion=27" > "$daemon_file"
restore_jdk_move_entries >/dev/null 2>&1
[ "$(cat "$daemon_file")" = "$original" ] || fail "a kill while Gradle writes puts the file back"

if [ "$failures" -gt 0 ]; then
    echo "jdk-move.sh: $failures check(s) failed" >&2
    exit 1
fi
echo "jdk-move.sh: all checks passed"
