#!/usr/bin/env bash
# The JDKs the workspace installs itself, from Adoptium, each verified by its GPG signature against the key pinned in policy/jdk-signing-key.txt. Homebrew can't
# hold them: it has no cask for a non-LTS major, and upgrading its unversioned cask to a new major uninstalls the old one. Gradle's own JDK download stays off.
#
# Sourced by ensure-workspace-requirements.sh after jdk-version.sh.

jdk_signing_key_file="$workspace_root/policy/jdk-signing-key.txt"
jdk_signing_keyring="$workspace_root/.workspace-run-state/jdk-signing-keyring"
# Each install the workspace made has a marker here naming its release, its folder and the key that verified it; only marked installs count, and only they are
# ever removed.
jdk_install_markers_dir="$workspace_root/.workspace-run-state/jdk-installs"
readonly jdk_signing_key_server="https://keyserver.ubuntu.com/pks/lookup"

# Where macOS looks for a user's JDKs; Gradle and /usr/libexec/java_home find them there.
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

# The primary key fingerprints in a keyring.
keyring_fingerprints() {
    gpg --homedir "$1" --batch --no-tty --no-autostart --with-colons --fingerprint 2>/dev/null | awk -F: '$1 == "pub" { primary = 1; next } $1 == "fpr" && primary { print $10; primary = 0 }'
}

# The workspace's keyring, holding the pinned key and nothing else: fetched by its fingerprint and refused unless it is exactly that key. A keyring of public
# keys needs no gpg agent, and gpg fails when it can't reach one (a keyring path too long for the agent's socket, say) even after importing the key, so what
# decides is the keyring's content, never gpg's exit status.
ensure_jdk_signing_keyring() {
    local fingerprint="$1"
    local staging key

    [ "$(keyring_fingerprints "$jdk_signing_keyring")" != "$fingerprint" ] || return 0
    mkdir -p "$(dirname "$jdk_signing_keyring")"
    staging=$(mktemp -d "$jdk_signing_keyring.XXXXXX")
    chmod 700 "$staging"
    key="$staging/key.asc"
    if ! curl -fsSL -o "$key" "$jdk_signing_key_server?op=get&options=mr&search=0x$fingerprint"; then
        rm -rf "$staging"
        echo "Failed to fetch the JDK signing key $fingerprint from $jdk_signing_key_server" >&2
        return 1
    fi
    gpg --homedir "$staging" --batch --no-tty --no-autostart --quiet --import "$key" >/dev/null 2>&1 || true
    if [ "$(keyring_fingerprints "$staging")" != "$fingerprint" ]; then
        rm -rf "$staging"
        echo "The key server returned a key other than the pinned JDK signing key $fingerprint; nothing was installed" >&2
        return 1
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

# The folder a release installs into.
jdk_install_folder() { printf '%s/temurin-%s.jdk\n' "$(jdk_installs_dir)" "${1#jdk-}"; }

# The marker file of a release, and a field of a marker.
jdk_install_marker() { printf '%s/%s.marker\n' "$jdk_install_markers_dir" "$1"; }
jdk_marker_field() { sed -n "s/^$2=//p" "$1"; }

# Whether a release is installed by the workspace: marked, with its JDK still in place.
jdk_release_installed() {
    local marker

    marker=$(jdk_install_marker "$1")
    [ -f "$marker" ] && [ -x "$(jdk_marker_field "$marker" path)/Contents/Home/bin/java" ]
}

# Installs the newest build of a JDK major that is old enough (or allowed by an override), unless the workspace already installed it. Reports each newer build
# held back. Downloads go to a temporary folder in the run state, and the unpacked JDK moves into place in one rename, so an install is complete or absent.
install_workspace_jdk() {
    local major="$1"
    local fingerprint builds release published link signature_link age_hold status chosen=""

    fingerprint=$(pinned_jdk_signing_key) || return 1
    builds=$(adoptium_jdk_builds "$major" DESC) || { echo "Failed to read Adoptium's builds of JDK $major" >&2; return 1; }
    while read -r release published link signature_link; do
        [ -n "$release" ] || continue
        age_hold=$(jdk_release_age_hold "$major" "$release" "$published") && status=0 || status=$?
        [ "$status" -ne 2 ] || return 1
        if [ "$status" -eq 0 ]; then
            chosen="$release $link $signature_link"
            break
        fi
        echo "Holding back JDK build $release $age_hold"
    done <<< "$builds"
    if [ -z "$chosen" ]; then
        echo "No build of JDK $major is old enough to install yet" >&2
        return 1
    fi
    read -r release link signature_link <<< "$chosen"
    if jdk_release_installed "$release"; then
        return 0
    fi
    ensure_jdk_signing_keyring "$fingerprint" || return 1
    install_verified_jdk_release "$major" "$release" "$link" "$signature_link" "$fingerprint"
}

install_verified_jdk_release() {
    local major="$1"
    local release="$2"
    local link="$3"
    local signature_link="$4"
    local fingerprint="$5"
    local downloads unpacked folder tarball signature

    folder=$(jdk_install_folder "$release")
    if [ -e "$folder" ]; then
        echo "$folder exists but the workspace didn't install it; move it away, then rerun" >&2
        return 1
    fi
    echo "Installing JDK $release from Adoptium..."
    mkdir -p "$workspace_root/.workspace-run-state" "$(jdk_installs_dir)" "$jdk_install_markers_dir"
    downloads=$(mktemp -d "$workspace_root/.workspace-run-state/jdk-download.XXXXXX")
    tarball="$downloads/${link##*/}"
    signature="$downloads/${signature_link##*/}"
    if ! curl -fsSL --proto '=https' -o "$tarball" "$link" || ! curl -fsSL --proto '=https' -o "$signature" "$signature_link"; then
        rm -rf "$downloads"
        echo "Failed to download JDK $release from $link" >&2
        return 1
    fi
    if ! signature_verifies "$tarball" "$signature" "$fingerprint"; then
        rm -rf "$downloads"
        echo "The signature of ${link##*/} doesn't verify against the pinned JDK signing key $fingerprint; nothing was installed" >&2
        return 1
    fi
    if ! tarball_stays_inside "$tarball" "$release"; then
        rm -rf "$downloads"
        echo "${link##*/} holds entries outside its folder $release, or absolute or '..' paths; nothing was installed" >&2
        return 1
    fi
    unpacked=$(mktemp -d "$(jdk_installs_dir)/.workspace-install.XXXXXX")
    if ! tar -xzf "$tarball" -C "$unpacked" || [ ! -x "$unpacked/$release/Contents/Home/bin/java" ]; then
        rm -rf "$downloads" "$unpacked"
        echo "${link##*/} didn't unpack into a JDK; nothing was installed" >&2
        return 1
    fi
    mv "$unpacked/$release" "$folder"
    rm -rf "$downloads" "$unpacked"
    printf 'release=%s\nmajor=%s\npath=%s\nsigning-key=%s\n' "$release" "$major" "$folder" "$fingerprint" > "$(jdk_install_marker "$release").tmp"
    mv "$(jdk_install_marker "$release").tmp" "$(jdk_install_marker "$release")"
    echo "Installed JDK $release in $folder, verified against the JDK signing key $fingerprint"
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

# Fails, naming the missing JDK and the command that installs it, unless the workspace installed a build of the major.
verify_workspace_jdk() {
    local major="$1"

    [ -z "$(installed_jdk_releases "$major")" ] || return 0
    echo "Missing JDK $major, the JDK version the listed repos name in $daemon_jvm_properties_path: the workspace installs it from Adoptium, verified by signature, so a JDK installed another way doesn't count. Run: just ensure-workspace-requirements" >&2
    return 1
}

# Removes every JDK the workspace installed except the newest build of the given major. Only marked installs are touched, and only inside the installs folder.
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
            rm -rf "$folder"
        fi
        rm -f "$marker"
        echo "Removed JDK $release, which no listed repo names any more"
    done
}
