#!/usr/bin/env bash
# The JDKs the workspace installs itself, from Adoptium, each verified by its GPG signature against the key pinned in policy/jdk-signing-key.txt, and by its
# archive's SHA-256 where policy/jdk-build-checksums.txt pins one. Homebrew can't hold them: it has no cask for a non-LTS major, and upgrading its unversioned
# cask to a new major uninstalls the old one. Gradle's own JDK download and detection stay off: the workspace runs Gradle on these installs (workspace_jdk_home).
#
# install_workspace_jdk returns 0 when the build is installed, 3 when an archive, a signature or the key fails verification (nothing is installed, and the
# caller stops), 4 when Adoptium or GitHub can't be read, and 1 for anything else.
#
# Sourced by ensure-workspace-requirements.sh, workspace.sh and run-license-audit.sh, after jdk-version.sh.

jdk_signing_key_file="$workspace_root/policy/jdk-signing-key.txt"
jdk_build_checksums_file="$workspace_root/policy/jdk-build-checksums.txt"
jdk_signing_keyring="$workspace_root/.workspace-run-state/jdk-signing-keyring"
# Each install the workspace made has a marker here naming its release, its folder and the key that verified it; only marked installs verified by the pinned
# key count, and only marked installs are ever removed.
jdk_install_markers_dir="$workspace_root/.workspace-run-state/jdk-installs"
# Held while an install runs, so two installs never unpack into the same folder.
jdk_install_lock="$workspace_root/.workspace-run-state/jdk-install.lock"
readonly jdk_signing_key_server="https://keyserver.ubuntu.com/pks/lookup"
readonly jdk_verification_failed=3
readonly jdk_source_unreachable=4

# Reads the flags of a command that installs the JDK version (release-age.sh): --jvm-minimum-release-age, and --skip-release-age-for, whose one name that can
# apply is jdk, so any other is refused before anything runs. Sets the release-age variables the install reads, overwriting any value inherited.
parse_jdk_install_flags() {
    local unknown

    release_age_parse_flags "--jvm-minimum-release-age --skip-release-age-for" "$@" || exit 1
    unknown=$(printf '%s\n' "$jdk_release_age_name" | release_age_unknown_names)
    if [ -n "$unknown" ]; then
        echo "--skip-release-age-for: this command installs only JDK builds, named $jdk_release_age_name, not $(printf '%s\n' "$unknown" | sed "s/.*/'&'/" | paste -sd, - | sed 's/,/, /g')" >&2
        exit 1
    fi
    export WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS=0
    export WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS="$release_age_flag_jvm_minimum_seconds"
    export WORKSPACE_SKIP_RELEASE_AGE_FOR="$release_age_flag_names"
}

# Where macOS looks for a user's JDKs; /usr/libexec/java_home finds them there.
jdk_installs_dir() { printf '%s\n' "$HOME/Library/Java/JavaVirtualMachines"; }

# The pinned fingerprint: the one line of the key file that isn't a comment.
pinned_jdk_signing_key() {
    local fingerprint

    fingerprint=$(grep -Ev '^[[:space:]]*(#|$)' "$jdk_signing_key_file" | tr -d '[:space:]')
    if ! [[ "$fingerprint" =~ ^[0-9A-F]{40}$ ]]; then
        echo "$jdk_signing_key_file must hold one 40-digit upper-case fingerprint" >&2
        return 1
    fi
    printf '%s\n' "$fingerprint"
}

# The SHA-256 pinned for an archive, by its asset name, or nothing when none is; fails on a malformed line, so a damaged pin never lets anything in.
pinned_jdk_archive_sha256() {
    local asset="$1"
    local line_asset sha256 rest

    [ -f "$jdk_build_checksums_file" ] || return 0
    while read -r line_asset sha256 rest; do
        if ! [[ "$line_asset" =~ ^OpenJDK[0-9]+U-jdk_[a-z0-9]+_mac_hotspot_[0-9._]+\.tar\.gz$ && "$sha256" =~ ^[0-9a-f]{64}$ && -z "$rest" ]]; then
            echo "Malformed line in $jdk_build_checksums_file: $line_asset $sha256 $rest (expected: asset-name sha256)" >&2
            return 1
        fi
        [ "$line_asset" != "$asset" ] || printf '%s\n' "$sha256"
    done < <(grep -Ev '^[[:space:]]*(#|$)' "$jdk_build_checksums_file")
}

# Each primary key in a keyring, as "fingerprint validity": gpg's validity is r for a revoked key and e for an expired one.
keyring_keys() {
    gpg --homedir "$1" --batch --no-tty --no-autostart --with-colons --fingerprint 2>/dev/null | awk -F: '$1 == "pub" { validity = $2; primary = 1; next } $1 == "fpr" && primary { print $10, validity; primary = 0 }'
}

# Fetches the pinned key afresh into a keyring of its own, which then holds that key and nothing else. Refuses (status 3) a key server answer holding any other
# key, or the key revoked or expired. A keyring of public keys needs no gpg agent, and gpg fails when it can't reach one (a keyring path too long for the
# agent's socket, say) even after importing the key, so what decides is the keyring's content, never gpg's exit status.
refresh_jdk_signing_keyring() {
    local fingerprint="$1"
    local staging key keys

    mkdir -p "$(dirname "$jdk_signing_keyring")"
    staging=$(mktemp -d "$jdk_signing_keyring.XXXXXX")
    chmod 700 "$staging"
    key="$staging/key.asc"
    if ! "${https_only_curl[@]}" -o "$key" "$jdk_signing_key_server?op=get&options=mr&search=0x$fingerprint"; then
        rm -rf "$staging"
        echo "Failed to fetch the JDK signing key $fingerprint from $jdk_signing_key_server" >&2
        return 1
    fi
    gpg --homedir "$staging" --batch --no-tty --no-autostart --quiet --import "$key" >/dev/null 2>&1 || true
    keys=$(keyring_keys "$staging")
    if [ "$(printf '%s\n' "$keys" | awk 'NF { print $1 }')" != "$fingerprint" ]; then
        rm -rf "$staging"
        echo "The key server returned a key other than the pinned JDK signing key $fingerprint, or more than it; nothing was installed" >&2
        return "$jdk_verification_failed"
    fi
    if [[ "$keys" == *" r" || "$keys" == *" e" ]]; then
        rm -rf "$staging"
        echo "The pinned JDK signing key $fingerprint is revoked or expired; nothing was installed. Check Adoptium's verification guide for its current key, then update $jdk_signing_key_file" >&2
        return "$jdk_verification_failed"
    fi
    rm -f "$key"
    rm -rf "$jdk_signing_keyring"
    mv "$staging" "$jdk_signing_keyring"
}

# Whether the signature verifies the file against the pinned key alone: gpg must report a valid signature whose primary key is the pinned one, from a key that
# is neither revoked nor expired. Its status lines decide, not its exit status, which an unreachable agent can fail on its own.
signature_verifies() {
    local file="$1"
    local signature="$2"
    local fingerprint="$3"
    local status

    status=$(gpg --homedir "$jdk_signing_keyring" --batch --no-tty --no-autostart --status-fd 1 --verify "$signature" "$file" 2>/dev/null) || true
    ! printf '%s\n' "$status" | grep -Eq '^\[GNUPG:\] (BADSIG|ERRSIG|EXPKEYSIG|REVKEYSIG|EXPSIG) ' || return 1
    printf '%s\n' "$status" | awk -v fingerprint="$fingerprint" '$1 == "[GNUPG:]" && $2 == "VALIDSIG" && $NF == fingerprint { found = 1 } END { exit !found }'
}

# Whether every entry of the tarball sits inside the given top folder, with no absolute path and no `..`. bsdtar refuses both on extraction too, and refuses to
# extract through a symbolic link; this check refuses the whole archive first.
tarball_stays_inside() {
    local tarball="$1"
    local top="$2"
    local entries

    entries=$(tar -tzf "$tarball" 2>/dev/null) || return 1
    [ -n "$entries" ] || return 1
    printf '%s\n' "$entries" | awk -v top="$top" '
        { name = $0; sub(/\/$/, "", name) }
        name != top && index($0, top "/") != 1 { bad = 1 }
        $0 ~ /^\// || $0 ~ /(^|\/)\.\.(\/|$)/ { bad = 1 }
        END { exit bad }'
}

# A value of an unpacked JDK's release file, without its quotes.
jdk_release_file_value() { sed -n "s/^$2=\"\(.*\)\"$/\1/p" "$1/release"; }

# Whether an unpacked JDK says it is the chosen release, for this machine: its release file's JAVA_VERSION, IMPLEMENTOR_VERSION and OS_ARCH.
jdk_is_release() {
    local home="$1"
    local release="$2"
    local version="${2#jdk-}"
    local architecture

    architecture=$(adoptium_architecture) || return 1
    [ "$architecture" != x64 ] || architecture=x86_64
    [ "$(jdk_release_file_value "$home" JAVA_VERSION)" = "${version%%+*}" ] \
        && [ "$(jdk_release_file_value "$home" IMPLEMENTOR_VERSION)" = "Temurin-$version" ] \
        && [ "$(jdk_release_file_value "$home" OS_ARCH)" = "$architecture" ]
}

# When GitHub says the release's archive was uploaded, in epoch seconds; "unknown" when the release lists the archive without a readable time; nothing when it
# doesn't list the archive. Returns 4 when GitHub can't be read (offline, or over its limit on requests). An archive uploaded again restarts its age.
github_asset_published_epoch() {
    local major="$1"
    local release="$2"
    local asset="$3"
    local tag="${2//+/%2B}"
    local response

    response=$("${https_only_curl[@]}" "https://api.github.com/repos/adoptium/temurin$major-binaries/releases/tags/$tag" 2>/dev/null) \
        || return "$jdk_source_unreachable"
    printf '%s\n' "$response" \
        | jq -r --arg asset "$asset" '[.assets[]? | select(.name == $asset)] | if length == 0 then empty else (first | .updated_at | try (fromdateiso8601 | floor | tostring) catch "unknown") end' \
            2>/dev/null || return "$jdk_source_unreachable"
}

# The folder a release installs into.
jdk_install_folder() { printf '%s/temurin-%s.jdk\n' "$(jdk_installs_dir)" "${1#jdk-}"; }

# The marker file of a release, and a field of a marker.
jdk_install_marker() { printf '%s/%s.marker\n' "$jdk_install_markers_dir" "$1"; }
jdk_marker_field() { sed -n "s/^$2=//p" "$1"; }

# Whether a release is installed by the workspace: marked, verified by the pinned key, with its JDK in place.
jdk_release_installed() {
    local marker fingerprint

    marker=$(jdk_install_marker "$1")
    fingerprint=$(pinned_jdk_signing_key) || return 1
    [ -f "$marker" ] && [ "$(jdk_marker_field "$marker" signing-key)" = "$fingerprint" ] && [ -x "$(jdk_marker_field "$marker" path)/Contents/Home/bin/java" ]
}

# The releases the workspace installed for a major, oldest first.
installed_jdk_releases() {
    local major="$1"
    local marker

    for marker in "$jdk_install_markers_dir"/*.marker; do
        [ -f "$marker" ] || continue
        [ "$(jdk_marker_field "$marker" major)" = "$major" ] || continue
        jdk_release_installed "$(jdk_marker_field "$marker" release)" || continue
        jdk_marker_field "$marker" release
    done | sort -V
}

# The Java home of the newest build of a major the workspace installed: what every Gradle and licence-runner process it starts runs on.
workspace_jdk_home() {
    local major="$1"
    local release

    release=$(installed_jdk_releases "$major" | tail -n 1)
    if [ -z "$release" ]; then
        echo "No verified install of JDK $major: run just ensure-workspace-requirements" >&2
        return 1
    fi
    printf '%s/Contents/Home\n' "$(jdk_marker_field "$(jdk_install_marker "$release")" path)"
}

# Keeps Gradle off every JDK but the one it's given: detection of other JDKs (including those Gradle provisioned before) is off both for the client choosing the
# daemon's JDK, through a system property in GRADLE_OPTS, and for the build's toolchains, through a Gradle property in the environment.
readonly gradle_auto_detect_off="org.gradle.java.installations.auto-detect=false"
# Gradle hands a build to any idle daemon whose JDK meets the daemon file's criteria, whichever JDK install it runs on, so a daemon an IDE or a hand-run
# ./gradlew started on another JDK of the same major could serve the workspace's builds. The workspace's Gradle processes keep a daemon registry of their
# own, where only daemons they started, on the workspace's installs, are found.
readonly gradle_daemon_registry="org.gradle.daemon.registry.base"
gradle_daemons_dir="$workspace_root/.workspace-run-state/gradle-daemons"

# The environment, one VARIABLE=value per line, that runs a command on the workspace's verified install of the JDK version the repo in the given directory
# names, and nothing else. It goes on the processes the workspace starts, never on your shell.
workspace_jdk_environment() {
    local repo_dir="$1"
    local version java_home

    version=$(daemon_jdk_version "$repo_dir") || return 1
    java_home=$(workspace_jdk_home "$version") || return 1
    printf '%s\n' "JAVA_HOME=$java_home" "GRADLE_OPTS=${GRADLE_OPTS:+$GRADLE_OPTS }-D$gradle_auto_detect_off -D$gradle_daemon_registry=$gradle_daemons_dir" \
        "ORG_GRADLE_PROJECT_$gradle_auto_detect_off"
}

# Runs a command in the environment workspace_jdk_environment gives for the repo in the given directory.
with_workspace_jdk() {
    local repo_dir="$1"
    local environment=()
    local variables variable
    shift

    variables=$(workspace_jdk_environment "$repo_dir") || return 1
    while IFS= read -r variable; do
        environment+=("$variable")
    done <<< "$variables"
    env "${environment[@]}" "$@"
}

# Installs the newest build of a JDK major that is old enough (or allowed by an override or this run's --skip-release-age-for=jdk), unless the workspace already installed it or a newer build. Reports
# each newer build held back. One install runs at a time.
install_workspace_jdk() {
    local major="$1"
    local status

    if ! take_lock "$jdk_install_lock"; then
        echo "Another JDK install is running (see above); rerun once it finishes" >&2
        return 1
    fi
    choose_and_install_jdk_build "$major" && status=0 || status=$?
    drop_lock "$jdk_install_lock"
    return "$status"
}

choose_and_install_jdk_build() {
    local major="$1"
    local fingerprint builds chosen newest release link signature_link status

    fingerprint=$(pinned_jdk_signing_key) || return 1
    builds=$(adoptium_jdk_builds "$major" DESC) || { echo "Failed to read Adoptium's builds of JDK $major" >&2; return "$jdk_source_unreachable"; }
    chosen=$(adoptable_jdk_build "$major" "$builds") && status=0 || status=$?
    [ "$status" -eq 0 ] || return "$status"
    if [ -z "$chosen" ]; then
        echo "No build of JDK $major is old enough to install yet" >&2
        return 1
    fi
    read -r release link signature_link <<< "$chosen"
    newest=$(installed_jdk_releases "$major" | tail -n 1)
    if [ -n "$newest" ] && [ "$(printf '%s\n%s\n' "$release" "$newest" | sort -V | tail -n 1)" = "$newest" ]; then
        [ "$release" = "$newest" ] || echo "Keeping JDK $newest: the newest build Adoptium lists that may be installed, $release, is older"
        return 0
    fi
    refresh_jdk_signing_keyring "$fingerprint" || return
    install_verified_jdk_release "$major" "$release" "$link" "$signature_link" "$fingerprint"
}

# The newest build that may be installed, as "release link signature-link": one whose archive GitHub lists, and, under a JVM minimum release age, old enough by
# both Adoptium's time and GitHub's upload time of its archive (the later counts), or allowed by an override or this run's --skip-release-age-for=jdk. A build no
# newer than the newest the workspace installed is never installed, so GitHub isn't asked about it. The name lifts the age only: a build whose archive GitHub
# doesn't list is held back whatever the names. Reports each newer build held back (report_jdk_summary_line); returns 4 when GitHub can't be read about a build
# that would be installed.
adoptable_jdk_build() {
    local major="$1"
    local builds="$2"
    local release published link signature_link uploaded age_hold status newest minimum adoptium_old_enough taken_by_name

    minimum=$(release_age_jvm_minimum_seconds) || return 1
    newest=$(installed_jdk_releases "$major" | tail -n 1)
    while read -r release published link signature_link; do
        [ -n "$release" ] || continue
        age_hold=$(jdk_release_age_hold "$major" "$release" "$published") && status=0 || status=$?
        [ "$status" -ne 2 ] || return 1
        taken_by_name=0
        if [ "$status" -eq 3 ]; then status=0; taken_by_name=1; fi
        if [ "$status" -eq 0 ] && [ -n "$newest" ] && [ "$(printf '%s\n%s\n' "$release" "$newest" | sort -V | tail -n 1)" = "$newest" ]; then
            printf '%s %s %s\n' "$release" "$link" "$signature_link"
            return 0
        fi
        if [ "$status" -eq 0 ]; then
            if ! uploaded=$(github_asset_published_epoch "$major" "$release" "${link##*/}"); then
                echo "GitHub can't be read, so when the archive of JDK build $release was uploaded is unknown" >&2
                return "$jdk_source_unreachable"
            fi
            if [ -z "$uploaded" ]; then
                report_jdk_summary_line "Holding back JDK build $release: GitHub doesn't list its archive"
                continue
            fi
            adoptium_old_enough=0
            [ $(( published + minimum )) -gt "$(date -u +%s)" ] || adoptium_old_enough=1
            if [ "$minimum" -gt 0 ] && ! [[ "$uploaded" =~ ^[0-9]+$ ]]; then
                if ! release_age_skipped_for "$jdk_release_age_name"; then
                    report_jdk_summary_line "Holding back JDK build $release: $(release_age_unknown_clause "GitHub doesn't say when its archive was uploaded" "$minimum" "$jdk_release_age_name")"
                    continue
                fi
                taken_by_name=1
            elif [ "$minimum" -gt 0 ] && [ "$adoptium_old_enough" -eq 1 ] && [ "$uploaded" -gt "$published" ]; then
                age_hold=$(jdk_release_age_hold "$major" "$release" "$uploaded") && status=0 || status=$?
                [ "$status" -ne 2 ] || return 1
                if [ "$status" -eq 3 ]; then status=0; taken_by_name=1; fi
            fi
        fi
        if [ "$status" -eq 0 ]; then
            [ "$taken_by_name" -eq 0 ] || report_jdk_summary_line "$(release_age_allowing_line "JDK build $release" "$jdk_release_age_name")"
            printf '%s %s %s\n' "$release" "$link" "$signature_link"
            return 0
        fi
        report_jdk_summary_line "Holding back JDK build $release $age_hold"
    done <<< "$builds"
}

install_verified_jdk_release() {
    local major="$1"
    local release="$2"
    local link="$3"
    local signature_link="$4"
    local fingerprint="$5"
    local folder downloads unpacked tarball signature status

    folder=$(jdk_install_folder "$release")
    [ ! -e "$folder" ] || quarantine_jdk_folder "$folder" || return 1
    echo "Installing JDK $release from Adoptium..."
    mkdir -p "$workspace_root/.workspace-run-state" "$(jdk_installs_dir)" "$jdk_install_markers_dir"
    downloads=$(mktemp -d "$workspace_root/.workspace-run-state/jdk-download.XXXXXX")
    tarball="$downloads/${link##*/}"
    signature="$downloads/${signature_link##*/}"
    unpacked=$(mktemp -d "$(jdk_installs_dir)/.workspace-install.XXXXXX")
    verified_jdk_unpacked_into "$unpacked" "$release" "$link" "$signature_link" "$tarball" "$signature" "$fingerprint" && status=0 || status=$?
    if [ "$status" -eq 0 ]; then
        # The marker goes first: a kill between the two steps leaves a marker whose folder is missing, which counts as not installed, never a folder that
        # blocks the next install.
        printf 'release=%s\nmajor=%s\npath=%s\nsigning-key=%s\n' "$release" "$major" "$folder" "$fingerprint" > "$(jdk_install_marker "$release").tmp"
        mv "$(jdk_install_marker "$release").tmp" "$(jdk_install_marker "$release")"
        # A folder made where the install goes since it was cleared would take the JDK inside it instead: that refuses, dropping the marker.
        if ! mv "$unpacked/$release" "$folder"; then
            status=1
        elif [ -e "$folder/$release" ]; then
            rm -rf "$folder/$release"
            status=1
        fi
        if [ "$status" -ne 0 ]; then
            rm -f "$(jdk_install_marker "$release")"
            echo "Failed to move JDK $release into $folder (something else is there now); nothing was installed" >&2
        else
            echo "Installed JDK $release in $folder, verified against the JDK signing key $fingerprint"
        fi
    fi
    rm -rf "$downloads" "$unpacked"
    return "$status"
}

# Downloads the archive and its signature, verifies them, and unpacks the JDK into the given folder, checking it is the chosen release.
verified_jdk_unpacked_into() {
    local unpacked="$1"
    local release="$2"
    local link="$3"
    local signature_link="$4"
    local tarball="$5"
    local signature="$6"
    local fingerprint="$7"
    local pinned

    if ! "${https_only_curl[@]}" -o "$tarball" "$link" || ! "${https_only_curl[@]}" -o "$signature" "$signature_link"; then
        echo "Failed to download JDK $release from $link" >&2
        return 1
    fi
    if ! signature_verifies "$tarball" "$signature" "$fingerprint"; then
        echo "The signature of ${link##*/} doesn't verify against the pinned JDK signing key $fingerprint; nothing was installed" >&2
        return "$jdk_verification_failed"
    fi
    pinned=$(pinned_jdk_archive_sha256 "${link##*/}") || return "$jdk_verification_failed"
    if [ -n "$pinned" ] && [ "$(shasum -a 256 "$tarball" | awk '{ print $1 }')" != "$pinned" ]; then
        echo "${link##*/} doesn't match the SHA-256 pinned for it in $jdk_build_checksums_file; nothing was installed" >&2
        return "$jdk_verification_failed"
    fi
    if ! tarball_stays_inside "$tarball" "$release"; then
        echo "${link##*/} holds entries outside its folder $release, or absolute or '..' paths; nothing was installed" >&2
        return "$jdk_verification_failed"
    fi
    if ! tar -xzf "$tarball" -C "$unpacked" || [ ! -x "$unpacked/$release/Contents/Home/bin/java" ]; then
        echo "${link##*/} didn't unpack into a JDK; nothing was installed" >&2
        return "$jdk_verification_failed"
    fi
    if ! jdk_is_release "$unpacked/$release/Contents/Home" "$release"; then
        echo "${link##*/} holds a JDK whose release file doesn't name $release for this machine; nothing was installed" >&2
        return "$jdk_verification_failed"
    fi
}

# Moves a folder standing where an install goes into a quarantine folder beside the installs, where macOS and Gradle don't look, and says where: an install
# interrupted under an older layout, one whose marker was lost or names another key, or a folder the workspace didn't make. Nothing is deleted.
quarantine_jdk_folder() {
    local folder="$1"
    local quarantine

    quarantine="$(jdk_installs_dir)/.workspace-quarantine/$(basename "$folder").$(date -u +%Y%m%dT%H%M%SZ).$$"
    mkdir -p "$(dirname "$quarantine")" && mv "$folder" "$quarantine" || return 1
    echo "Moved $folder, which no verified install of the workspace's names, to $quarantine; delete it once you don't need it"
}

# Fails, naming the missing JDK and the command that installs it, unless the workspace installed a build of the major.
verify_workspace_jdk() {
    local major="$1"

    [ -z "$(installed_jdk_releases "$major")" ] || return 0
    echo "Missing JDK $major, the JDK version the listed repos name in $daemon_jvm_properties_path: the workspace installs it from Adoptium, verified by signature, so a JDK installed another way doesn't count. Run: just ensure-workspace-requirements" >&2
    return 1
}

# Removes every JDK the workspace installed except the newest build of the given major. Only marked installs are touched, and only inside the installs folder.
# Stops every Gradle daemon running on a JDK folder about to be removed, and waits for each to exit. Gradle hands a build to an idle daemon matching the
# daemon file's version and vendor even once its JDK's folder is gone, so after a patch upgrade the next build would otherwise fail on the removed patch. The
# processes are read before any filter runs, so the filter never finds itself.
stop_gradle_daemons_on() {
    local folder="$1"
    local processes pids pid tries=0

    processes=$(ps -axo pid=,command=)
    pids=$(printf '%s\n' "$processes" | awk -v home="$folder/Contents/Home/" 'index($0, home) && /GradleDaemon/ { print $1 }')
    [ -n "$pids" ] || return 0
    echo "Stopping the Gradle daemons running on $folder before removing it"
    for pid in $pids; do kill "$pid" 2>/dev/null || true; done
    while [ "$tries" -lt 40 ] && gradle_daemon_alive $pids; do
        sleep 0.25
        tries=$(( tries + 1 ))
    done
    for pid in $pids; do ! kill -0 "$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true; done
}

gradle_daemon_alive() {
    local pid

    for pid in "$@"; do
        ! kill -0 "$pid" 2>/dev/null || return 0
    done
    return 1
}

# Deletes the logs of the workspace's Gradle daemons older than fourteen days: Gradle prunes daemon logs only in its user home's own registry.
prune_workspace_gradle_daemon_logs() {
    [ -d "$gradle_daemons_dir" ] || return 0
    find "$gradle_daemons_dir" -mindepth 2 -maxdepth 2 -type f -name 'daemon-*.out.log' -mtime +14 -delete
}

remove_unneeded_workspace_jdks() {
    local keep_major="$1"
    local keep_release marker release folder

    keep_release=$(installed_jdk_releases "$keep_major" | tail -n 1)
    for marker in "$jdk_install_markers_dir"/*.marker; do
        [ -f "$marker" ] || continue
        release=$(jdk_marker_field "$marker" release)
        [ "$release" != "$keep_release" ] || continue
        folder=$(jdk_marker_field "$marker" path)
        if [[ "$folder" == "$(jdk_installs_dir)"/temurin-*.jdk && "$folder" != */../* ]]; then
            stop_gradle_daemons_on "$folder"
            rm -rf "$folder"
        fi
        rm -f "$marker"
        echo "Removed JDK $release, which no listed repo names any more"
    done
}
