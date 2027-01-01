#!/usr/bin/env bash
# Checks that the workspace requirements install, and verify, the listed repos' JDK version: from Adoptium, verified by signature against the pinned key (and
# by SHA-256 where one is pinned), through stub Homebrew, curl and gpg, with real tarballs. test-jdk-signatures.sh checks the signatures with real gpg.
set -uo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
failures=0
day=$(( 24 * 60 * 60 ))
now=$(date -u +%s)
key="0123456789ABCDEF0123456789ABCDEF01234567"
other_key="FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"
case "$(uname -m)" in arm64|aarch64) architecture=aarch64 os_arch=aarch64 ;; *) architecture=x64 os_arch=x86_64 ;; esac

fail() { echo "FAILED: $1" >&2; failures=$(( failures + 1 )); }

# A workspace whose listed repos name the given "repo|vendor|version" daemons, a Homebrew holding the shell's Temurin, a key server serving the given key, and
# no JDK installed.
fresh() {
    local served_key="$1" entry repo vendor version
    shift
    rm -rf "$sandbox/workspace" "$sandbox/shims" "$sandbox/home" "$sandbox/served" && mkdir -p "$sandbox/workspace/scripts" "$sandbox/workspace/policy" "$sandbox/shims" "$sandbox/home" "$sandbox/served"
    cp "$scripts/ensure-workspace-requirements.sh" "$scripts/jdk-version.sh" "$scripts/jdk-installs.sh" "$scripts/release-age.sh" "$sandbox/workspace/scripts/"
    printf '# the pinned key\n%s\n' "$key" > "$sandbox/workspace/policy/jdk-signing-key.txt"
    modules="workspace"
    for entry in "$@"; do
        IFS='|' read -r repo vendor version <<< "$entry"
        mkdir -p "$sandbox/workspace/$repo/gradle"
        printf 'toolchainVendor=%s\ntoolchainVersion=%s\n' "$vendor" "$version" > "$sandbox/workspace/$repo/gradle/gradle-daemon-jvm.properties"
        [ "$repo" = facts ] || modules="$modules $repo"
    done
    serve_key "$served_key"
    : > "$sandbox/routes" && : > "$sandbox/brew.calls" && : > "$sandbox/curl.calls" && : > "$sandbox/builds"
    route '*keyserver.ubuntu.com*'"$key"'*' "$sandbox/served/key.asc"
    stubs
}

serve_key() { printf 'KEY %s\n' "$1" > "$sandbox/served/key.asc"; }

# Serves a file for every URL matching a glob.
route() { printf '%s\t%s\n' "$1" "$2" >> "$sandbox/routes"; }

stubs() {
    cat > "$sandbox/shims/brew" <<SHIM
#!/usr/bin/env bash
echo "\$*" >> "$sandbox/brew.calls"
case "\$*" in
    "list --cask temurin"|"list --formula "*) exit 0 ;;
    "info --cask"*) echo '{"casks":[{"version":"1"}]}' ;;
    "info "*) echo '{"formulae":[{"versions":{"stable":"1"}}]}' ;;
esac
SHIM
    # curl: the routed file for the URL, written where -o says or to stdout; an unrouted URL fails as a 404 would. Each call is logged whole.
    cat > "$sandbox/shims/curl" <<SHIM
#!/usr/bin/env bash
echo "\$*" >> "$sandbox/curl.calls"
out="" url=""
while [ "\$#" -gt 0 ]; do
    case "\$1" in -o) out="\$2"; shift ;; --proto|--proto-redir) shift ;; -*) ;; *) url="\$1" ;; esac
    shift
done
while IFS=\$'\t' read -r pattern file; do
    case "\$url" in \$pattern) if [ -n "\$out" ]; then cp "\$file" "\$out"; else cat "\$file"; fi; exit 0 ;; esac
done < "$sandbox/routes"
exit 22
SHIM
    # gpg: a keyring holds the keys imported into it; a signature file reads "signed by <fingerprint>" or anything else, which is a bad signature.
    cat > "$sandbox/shims/gpg" <<'SHIM'
#!/usr/bin/env bash
home="" action="" files=()
while [ "$#" -gt 0 ]; do
    case "$1" in --homedir) home="$2"; shift ;; --import|--verify|--fingerprint) action="$1" ;; --status-fd) shift ;; -*) ;; *) files+=("$1") ;; esac
    shift
done
case "$action" in
    --import) awk '$1 == "KEY" { print $2 }' "${files[0]}" >> "$home/keys" ;;
    --fingerprint) [ -f "$home/keys" ] && awk '{ print "pub:-:2048:1:X:1:::-:::scESC:"; print "fpr:::::::::" $1 ":" }' "$home/keys" ;;
    --verify)
        signer=$(sed -n 's/^signed by //p' "${files[0]}")
        if [ -n "$signer" ] && grep -qx "$signer" "$home/keys" 2>/dev/null; then echo "[GNUPG:] VALIDSIG $signer 2026-11-18 1 0 4 0 1 10 00 $signer"; exit 0; fi
        echo "[GNUPG:] BADSIG 843C48A565F8F04B Someone"; exit 1 ;;
esac
SHIM
    for tool in docker just git; do printf '#!/usr/bin/env bash\nexit 0\n' > "$sandbox/shims/$tool"; done
    chmod +x "$sandbox/shims/"*
}

# The asset name and GitHub tag of a release.
asset_of() { local version="${1#jdk-}"; printf 'OpenJDK%sU-jdk_%s_mac_hotspot_%s.tar.gz\n' "$(major_of "$1")" "$architecture" "${version//+/_}"; }
tag_of() { printf '%s\n' "${1//+/%2B}"; }
major_of() { printf '%s' "$1" | sed -E 's/^jdk-([0-9]+).*/\1/'; }

# A JDK build Adoptium lists for a major, published this many days ago, with a signature by the given key, a tarball made by the given function, and an
# archive GitHub says was uploaded this many days ago (by default, when Adoptium published it).
build() {
    local release="$1"
    local age_days="$2"
    local signer="$3"
    local tarball_maker="${4:-jdk_tarball}"
    local upload_age_days="${5:-$2}"
    local major file tag

    major=$(major_of "$release")
    file=$(asset_of "$release")
    tag=$(tag_of "$release")
    "$tarball_maker" "$release" "$sandbox/served/$file"
    printf 'signed by %s\n' "$signer" > "$sandbox/served/$file.sig"
    jq -n --arg name "$file" --argjson uploaded "$(( now - upload_age_days * day ))" '{assets: [{name: $name, updated_at: ($uploaded | todate)}]}' > "$sandbox/served/$file.release.json"
    route "*/temurin$major-binaries/releases/download/$tag/$file" "$sandbox/served/$file"
    route "*/temurin$major-binaries/releases/download/$tag/$file.sig" "$sandbox/served/$file.sig"
    route "*api.github.com/repos/adoptium/temurin$major-binaries/releases/tags/$tag" "$sandbox/served/$file.release.json"
    printf '%s %s %s\n' "$major" "$release" "$(( now - age_days * day ))" >> "$sandbox/builds"
}

# Adoptium's assets endpoint for each major, newest first, from the builds declared, with the links each release gives, or the given link for every build.
publish_builds() {
    local link_override="${1:-}"
    local major

    for major in $(awk '{ print $1 }' "$sandbox/builds" | sort -u); do
        awk -v major="$major" '$1 == major' "$sandbox/builds" | sort -k3 -nr | while read -r _ release published; do
            link="${link_override:-https://github.com/adoptium/temurin$major-binaries/releases/download/$(tag_of "$release")/$(asset_of "$release")}"
            jq -n --arg release "$release" --argjson published "$published" --arg link "$link" \
                '{release_name: $release, binaries: [{updated_at: ($published | todate), package: {link: $link, signature_link: ($link + ".sig")}}]}'
        done | jq -s . > "$sandbox/served/builds-$major.json"
        route "*/assets/feature_releases/$major/ga*" "$sandbox/served/builds-$major.json"
    done
}

# A JDK tarball for a release, whose release file names the given version (by default, the release's).
jdk_tarball() {
    local release="$1"
    local tarball="$2"
    local named="${3:-$1}"
    local folder="$sandbox/tarball-source"
    local version="${named#jdk-}"

    rm -rf "$folder" && mkdir -p "$folder/$release/Contents/Home/bin"
    printf '#!/bin/sh\necho %s\n' "$release" > "$folder/$release/Contents/Home/bin/java" && chmod +x "$folder/$release/Contents/Home/bin/java"
    printf 'IMPLEMENTOR="Eclipse Adoptium"\nIMPLEMENTOR_VERSION="Temurin-%s"\nJAVA_VERSION="%s"\nOS_ARCH="%s"\n' "$version" "${version%%+*}" "$os_arch" > "$folder/$release/Contents/Home/release"
    tar -czf "$tarball" -C "$folder" "$release"
}

# A tarball whose release file names another build than the one it's listed as.
mislabelled_tarball() { jdk_tarball "$1" "$2" jdk-27.0.9+9; }

# A tarball whose entries reach outside its folder.
escaping_tarball() {
    python3 -I - "$1" "$2" <<'PYTHON'
import io, sys, tarfile
release, path = sys.argv[1], sys.argv[2]
with tarfile.open(path, "w:gz") as archive:
    for name in (release + "/Contents/Home/bin/java", release + "/../../escaped"):
        info = tarfile.TarInfo(name); data = b"#!/bin/sh\n"; info.size = len(data); info.mode = 0o755
        archive.addfile(info, io.BytesIO(data))
PYTHON
}

run() {
    output=$( HOME="$sandbox/home" PATH="$sandbox/shims:$PATH" bash "$sandbox/workspace/scripts/ensure-workspace-requirements.sh" "$1" "$modules" "${@:2}" 2>&1 )
    exit_code=$?
}

installed() { [ -x "$sandbox/home/Library/Java/JavaVirtualMachines/temurin-$1.jdk/Contents/Home/bin/java" ]; }
marker() { printf '%s\n' "$sandbox/workspace/.workspace-run-state/jdk-installs/$1.marker"; }

# Installing installs the listed repos' JDK version from Adoptium, verified against the pinned key, and checking then passes.
fresh "$key" "one|ADOPTIUM|27" "two|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; publish_builds
run install
[ "$exit_code" -eq 0 ] || fail "installing: $output"
installed 27.0.1+1 || fail "the JDK version is installed: $output"
grep -q "signing-key=$key" "$(marker jdk-27.0.1+1)" || fail "the install's marker names the key that verified it"
grep -Eqx '(install|upgrade) gnupg' "$sandbox/brew.calls" || fail "gnupg joins the workspace's formulae: $(cat "$sandbox/brew.calls")"
if grep -q 'temurin@' "$sandbox/brew.calls"; then fail "no temurin@<major> cask is installed: $(cat "$sandbox/brew.calls")"; fi
run check
[ "$exit_code" -eq 0 ] || fail "an installed JDK version passes the check: $output"

# Every request stays on HTTPS, redirects included.
if grep -v -e "--proto =https --proto-redir =https" "$sandbox/curl.calls" | grep -q .; then fail "every request stays on HTTPS: $(cat "$sandbox/curl.calls")"; fi

# Installing again downloads nothing.
: > "$sandbox/curl.calls"
run install
if grep -q 'tar.gz' "$sandbox/curl.calls"; then fail "an installed build isn't downloaded again"; fi

# A marker naming another signing key doesn't count as an install.
sed -i '' "s/^signing-key=.*/signing-key=$other_key/" "$(marker jdk-27.0.1+1)"
run check
[ "$exit_code" -ne 0 ] || fail "a marker naming another key doesn't count"

# Installing a newer build fetches the key again, and refuses a key server now serving another key, as failed verification.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; publish_builds
run install
build jdk-27.0.2+3 20 "$key"; publish_builds
serve_key "$other_key"
run install-jdk 27
[ "$exit_code" -eq 3 ] && ! installed 27.0.2+3 || fail "a newer install refetches the key and refuses another one: $exit_code $output"

# A bad signature installs nothing, naming the file, as failed verification.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$other_key"; publish_builds
run install-jdk 27
[ "$exit_code" -eq 3 ] || fail "a bad signature fails verification: $exit_code"
case "$output" in *"$(asset_of jdk-27.0.1+1) doesn't verify against the pinned JDK signing key"*) ;; *) fail "a bad signature names the file: $output" ;; esac
if installed 27.0.1+1; then fail "a bad signature installs nothing"; fi

# A key server serving another key installs nothing.
fresh "$other_key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; publish_builds
run install
[ "$exit_code" -ne 0 ] && ! installed 27.0.1+1 || fail "a key other than the pinned one installs nothing: $output"

# An archive must match the SHA-256 pinned for it, when one is.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; publish_builds
printf '%s %s\n' "$(asset_of jdk-27.0.1+1)" "$(printf '0%.0s' {1..64})" > "$sandbox/workspace/policy/jdk-build-checksums.txt"
run install-jdk 27
[ "$exit_code" -eq 3 ] && ! installed 27.0.1+1 || fail "an archive not matching its pinned SHA-256 fails verification: $exit_code $output"
case "$output" in *"doesn't match the SHA-256 pinned for it"*) ;; *) fail "a pinned SHA-256 mismatch is named: $output" ;; esac
printf '%s %s\n' "$(asset_of jdk-27.0.1+1)" "$(shasum -a 256 "$sandbox/served/$(asset_of jdk-27.0.1+1)" | awk '{ print $1 }')" > "$sandbox/workspace/policy/jdk-build-checksums.txt"
run install-jdk 27
installed 27.0.1+1 || fail "an archive matching its pinned SHA-256 installs: $output"

# A tarball whose release file names another build installs nothing.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key" mislabelled_tarball; publish_builds
run install-jdk 27
[ "$exit_code" -eq 3 ] && ! installed 27.0.1+1 || fail "a mislabelled JDK fails verification: $exit_code $output"

# An entry whose link isn't the one its release gives is skipped, and named.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; publish_builds "https://github.com/adoptium/temurin27-binaries/releases/download/jdk-27.0.1%2B1/../evil/$(asset_of jdk-27.0.1+1)"
run install-jdk 27
[ "$exit_code" -ne 0 ] && ! installed 27.0.1+1 || fail "an entry with another link installs nothing"
case "$output" in *"Skipping a malformed Adoptium build entry: jdk-27.0.1+1"*) ;; *) fail "an entry with another link is named: $output" ;; esac

# With no JVM minimum release age, the newest build is installed whatever its age, once GitHub lists its archive.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; build jdk-27.0.2+3 0 "$key"; publish_builds
run install
installed 27.0.2+3 || fail "with no JVM minimum age, the newest build is installed: $output"
case "$output" in *"Holding back"*|*"Allowing"*) fail "with no JVM minimum age, nothing is held back: $output" ;; esac
grep -q "api.github.com/repos/adoptium/temurin27-binaries/releases/tags/jdk-27.0.2%2B3" "$sandbox/curl.calls" || fail "GitHub is asked whether the archive is there: $(cat "$sandbox/curl.calls")"

# Under a JVM minimum release age, a build younger than it is held back, and the previous patch is installed; so is one whose archive GitHub says was uploaded
# again lately, whatever Adoptium's time.
week=$(( 7 * day ))
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; build jdk-27.0.2+3 2 "$key"; build jdk-27.0.3+1 20 "$key" jdk_tarball 1; publish_builds
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$week run install
installed 27.0.1+1 || fail "the previous patch is installed: $output"
if installed 27.0.2+3 || installed 27.0.3+1; then fail "young builds are held back"; fi
case "$output" in *"Holding back JDK build jdk-27.0.2+3 until "*) ;; *) fail "a young build is reported: $output" ;; esac
case "$output" in *"Holding back JDK build jdk-27.0.3+1 until "*) ;; *) fail "a build uploaded again lately is held back: $output" ;; esac

# An unexpired override installs a young build; a later run never installs an older build than it.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; build jdk-27.0.2+3 2 "$key"; publish_builds
printf 'jdk 27 jdk-27.0.2+3 2999-01-01 the owner moves now\n' > "$sandbox/workspace/policy/release-age-overrides.txt"
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$week run install
installed 27.0.2+3 || fail "an override installs a young build: $output"
rm "$sandbox/workspace/policy/release-age-overrides.txt"
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$week run install
if installed 27.0.1+1; then fail "an older build than the newest installed isn't installed"; fi
case "$output" in *"Keeping JDK jdk-27.0.2+3"*) ;; *) fail "keeping the newer install is reported: $output" ;; esac

# A build held back for its age (here by GitHub's upload time, Adoptium's being old enough) says until when and how to take it now, and is kept for the update
# summary when the update asks for it.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; build jdk-27.0.2+3 20 "$key" jdk_tarball 2; publish_builds
rm -f "$sandbox/held"
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$week WORKSPACE_JDK_SUMMARY_LINES_FILE="$sandbox/held" run install
held_line="Holding back JDK build jdk-27.0.2+3 until $(cd "$scripts" && source ./release-age.sh && release_age_until_time $(( now - 2 * day + week ))) (published $(cd "$scripts" && source ./release-age.sh && release_age_utc_time $(( now - 2 * day ))); minimum release age 7d); to take it now, add --skip-release-age-for=jdk"
case "$output" in *"$held_line"*) ;; *) fail "a build held back for its age says until when and how to take it now: $output" ;; esac
grep -qxF "$held_line" "$sandbox/held" 2>/dev/null || fail "a build held back is kept for the update summary: $(cat "$sandbox/held" 2>/dev/null)"

# The install's own flags, as `just ensure-workspace-requirements --jvm-minimum-release-age=7d --skip-release-age-for=jdk` passes them: the name installs the
# newest build whatever its age, saying so, and GitHub is still asked whether its archive is there, though its upload time now decides nothing.
: > "$sandbox/curl.calls"
rm -f "$sandbox/held"
WORKSPACE_JDK_SUMMARY_LINES_FILE="$sandbox/held" run install --jvm-minimum-release-age=7d --skip-release-age-for=jdk
installed 27.0.2+3 || fail "the name installs a young build: $output"
case "$output" in *"Allowing JDK build jdk-27.0.2+3 before its minimum release age: --skip-release-age-for=jdk"*) ;; *) fail "a build the name lets in is reported: $output" ;; esac
grep -qx "Allowing JDK build jdk-27.0.2+3 before its minimum release age: --skip-release-age-for=jdk" "$sandbox/held" 2>/dev/null || fail "a build the name lets in is kept for the update summary"
grep -q 'api.github.com' "$sandbox/curl.calls" || fail "the name still asks GitHub whether the archive is there: $(cat "$sandbox/curl.calls")"
# A build whose upload time GitHub doesn't give is taken by the name too; without it, it's held back, saying how to take it now.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; build jdk-27.0.2+3 20 "$key"; publish_builds
jq '.assets[0].updated_at = null' "$sandbox/served/$(asset_of jdk-27.0.2+3).release.json" > "$sandbox/release.json" && mv "$sandbox/release.json" "$sandbox/served/$(asset_of jdk-27.0.2+3).release.json"
run install --jvm-minimum-release-age=7d
! installed 27.0.2+3 || fail "a build of unknown upload time is held back"
case "$output" in *"Holding back JDK build jdk-27.0.2+3: its age is unknown (GitHub doesn't say when its archive was uploaded), so its 7d minimum release age can't be checked; to take it now, add --skip-release-age-for=jdk"*) ;; *) fail "a build of unknown upload time says how to take it now: $output" ;; esac
run install --jvm-minimum-release-age=7d --skip-release-age-for=jdk
installed 27.0.2+3 || fail "the name takes a build of unknown upload time: $output"
# Whatever the age and the names, a build whose archive GitHub doesn't list is held back, with no word of the name, which couldn't take it; and GitHub out of
# reach keeps carrying on with the installed build, as without the name.
for jvm_flags in "" "--jvm-minimum-release-age=7d --skip-release-age-for=jdk"; do
    fresh "$key" "one|ADOPTIUM|27"
    build jdk-27.0.1+1 30 "$key"; publish_builds
    run install
    build jdk-27.0.2+3 2 "$key"; publish_builds
    echo '{"assets":[]}' > "$sandbox/served/$(asset_of jdk-27.0.2+3).release.json"
    run install $jvm_flags
    ! installed 27.0.2+3 || fail "a build whose archive GitHub doesn't list isn't installed ($jvm_flags)"
    case "$output" in *"Holding back JDK build jdk-27.0.2+3: GitHub doesn't list its archive"*) ;; *) fail "a build whose archive GitHub doesn't list is held back ($jvm_flags): $output" ;; esac
    case "$output" in *"to take it now"*|*"Allowing"*) fail "a build whose archive GitHub doesn't list says nothing of the name ($jvm_flags): $output" ;; esac
    sed -i '' '/api.github.com/d' "$sandbox/routes"
    run install $jvm_flags
    [ "$exit_code" -eq 0 ] && ! installed 27.0.2+3 || fail "an unreadable GitHub carries on with the installed build ($jvm_flags): $exit_code $output"
    case "$output" in *"GitHub can't be read, so when the archive of JDK build jdk-27.0.2+3 was uploaded is unknown"*) ;; *) fail "an unreadable GitHub is reported ($jvm_flags): $output" ;; esac
done
# The install refuses, before it touches anything, a name it doesn't install and flags it doesn't take.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; publish_builds
run install --jvm-minimum-release-age=7d --skip-release-age-for=eclipse-temurin
[ "$exit_code" -ne 0 ] && ! installed 27.0.1+1 && [ ! -s "$sandbox/brew.calls" ] || fail "a name the install doesn't install stops it first: $exit_code $output"
case "$output" in *"--skip-release-age-for: this command installs only JDK builds, named jdk, not 'eclipse-temurin'"*) ;; *) fail "the name is refused, saying why: $output" ;; esac
run update-java --minimum-release-age=7d
[ "$exit_code" -ne 0 ] && ! installed 27.0.1+1 || fail "a flag the install doesn't take stops it first"

# The name lifts the age only: a young build it lets past the age with a bad signature, or not matching its pinned SHA-256, still fails verification and
# installs nothing.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.2+3 2 "$other_key"; publish_builds
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$week WORKSPACE_SKIP_RELEASE_AGE_FOR=jdk run install-jdk 27
[ "$exit_code" -eq 3 ] && ! installed 27.0.2+3 || fail "the name doesn't lift the signature check: $exit_code $output"
case "$output" in *"Allowing JDK build jdk-27.0.2+3 before its minimum release age: --skip-release-age-for=jdk"*"doesn't verify against the pinned JDK signing key"*) ;; *) fail "the signature fails a build the name let past the age: $output" ;; esac
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.2+3 2 "$key"; publish_builds
printf '%s %s\n' "$(asset_of jdk-27.0.2+3)" "$(printf '0%.0s' {1..64})" > "$sandbox/workspace/policy/jdk-build-checksums.txt"
WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS=$week WORKSPACE_SKIP_RELEASE_AGE_FOR=jdk run install-jdk 27
[ "$exit_code" -eq 3 ] && ! installed 27.0.2+3 || fail "the name doesn't lift a pinned SHA-256: $exit_code $output"
case "$output" in *"Allowing JDK build jdk-27.0.2+3 before its minimum release age: --skip-release-age-for=jdk"*"doesn't match the SHA-256 pinned for it"*) ;; *) fail "the pinned SHA-256 fails a build the name let past the age: $output" ;; esac

# A folder left where an install goes, with no marker (an interrupted install, say), is moved aside, and the install goes ahead.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; publish_builds
mkdir -p "$sandbox/home/Library/Java/JavaVirtualMachines/temurin-27.0.1+1.jdk/leftover"
run install
installed 27.0.1+1 && [ ! -e "$sandbox/home/Library/Java/JavaVirtualMachines/temurin-27.0.1+1.jdk/leftover" ] || fail "an unmarked folder is moved aside and the install goes ahead: $output"
ls "$sandbox/home/Library/Java/JavaVirtualMachines/.workspace-quarantine/"temurin-27.0.1+1.jdk.*/leftover >/dev/null 2>&1 || fail "the unmarked folder is kept in quarantine"

# An install while another runs is refused; a lock its owner left behind is taken over.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; publish_builds
mkdir -p "$sandbox/workspace/.workspace-run-state" && ln -s "$$" "$sandbox/workspace/.workspace-run-state/jdk-install.lock"
run install-jdk 27
[ "$exit_code" -ne 0 ] && ! installed 27.0.1+1 || fail "an install while another runs is refused"
case "$output" in *"The lock $sandbox/workspace/.workspace-run-state/jdk-install.lock is held by process $$"*"Another JDK install is running"*) ;; *) fail "the running install and its lock are named: $output" ;; esac
rm "$sandbox/workspace/.workspace-run-state/jdk-install.lock" && ln -s 999999 "$sandbox/workspace/.workspace-run-state/jdk-install.lock"
run install-jdk 27
installed 27.0.1+1 || fail "a lock left by an exited install is taken over: $output"
[ ! -e "$sandbox/workspace/.workspace-run-state/jdk-install.lock" ] && [ ! -e "$sandbox/workspace/.workspace-run-state/jdk-install.lock.takeover" ] \
    || fail "the install drops its lock and the takeover guard"

# Adoptium out of reach: with the JDK version installed, an update warns and carries on; without it, it fails.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; publish_builds
run install
sed -i '' '/assets\/feature_releases/d' "$sandbox/routes"
run update
[ "$exit_code" -eq 0 ] || fail "an unreachable Adoptium with the JDK version installed carries on: $output"
case "$output" in *"Warning: Adoptium or GitHub can't be read"*) ;; *) fail "an unreachable Adoptium is reported: $output" ;; esac
fresh "$key" "one|ADOPTIUM|27"
run update
[ "$exit_code" -ne 0 ] || fail "an unreachable Adoptium with nothing installed fails"

# GitHub out of reach: a build no newer than the installed one isn't looked up there, so an update passes; a newer build whose upload time can't be read
# counts as out of reach: with the JDK version installed, an update warns and carries on, and without it, it fails.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; publish_builds
run install
sed -i '' '/api.github.com/d' "$sandbox/routes" && : > "$sandbox/curl.calls"
run update
[ "$exit_code" -eq 0 ] || fail "an installed build needs no GitHub: $output"
if grep -q 'api.github.com' "$sandbox/curl.calls"; then fail "an installed build isn't looked up on GitHub: $(cat "$sandbox/curl.calls")"; fi
build jdk-27.0.2+3 20 "$key"; publish_builds
sed -i '' '/api.github.com/d' "$sandbox/routes"
run update
[ "$exit_code" -eq 0 ] && ! installed 27.0.2+3 || fail "an unreadable GitHub with the JDK version installed carries on: $exit_code $output"
case "$output" in *"GitHub can't be read, so when the archive of JDK build jdk-27.0.2+3 was uploaded is unknown"*"Warning: Adoptium or GitHub can't be read"*) ;; *) fail "an unreadable GitHub is reported: $output" ;; esac
run install-jdk 27
[ "$exit_code" -eq 4 ] || fail "an unreadable GitHub is out of reach: $exit_code"
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; publish_builds
sed -i '' '/api.github.com/d' "$sandbox/routes"
run update
[ "$exit_code" -ne 0 ] && ! installed 27.0.1+1 || fail "an unreadable GitHub with nothing installed fails"

# A folder made where the install goes after it was cleared refuses the install, leaving no marker and nothing inside it.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key"; publish_builds
printf '#!/usr/bin/env bash\ncase "$*" in *.workspace-install.*) mkdir -p "%s/home/Library/Java/JavaVirtualMachines/temurin-27.0.1+1.jdk" ;; esac\nexec /bin/mv "$@"\n' "$sandbox" > "$sandbox/shims/mv" && chmod +x "$sandbox/shims/mv"
run install-jdk 27
[ "$exit_code" -ne 0 ] && [ ! -e "$(marker jdk-27.0.1+1)" ] && [ ! -e "$sandbox/home/Library/Java/JavaVirtualMachines/temurin-27.0.1+1.jdk/jdk-27.0.1+1" ] \
    || fail "a folder made where the install goes refuses it: $exit_code $output"
case "$output" in *"Failed to move JDK jdk-27.0.1+1 into"*) ;; *) fail "a folder made where the install goes is named: $output" ;; esac
rm "$sandbox/shims/mv"

# Listed repos naming different JDK versions are refused, naming each, and nothing is installed.
fresh "$key" "one|ADOPTIUM|27" "two|ADOPTIUM|25"
build jdk-27.0.1+1 30 "$key"; publish_builds
run install
[ "$exit_code" -ne 0 ] || fail "different JDK versions fail"
case "$output" in *"one 27, two 25"*"Fix these files by hand"*) ;; *) fail "different JDK versions are named, with what fixes them: $output" ;; esac

# A repo left out of the module list (facts) is neither checked nor installed for.
fresh "$key" "one|ADOPTIUM|27" "facts|ADOPTIUM|25"
build jdk-27.0.1+1 30 "$key"; build jdk-25.0.2+10 300 "$key"; publish_builds
run install
[ "$exit_code" -eq 0 ] || fail "an unlisted repo isn't checked: $output"
if grep -q 'feature_releases/25/' "$sandbox/curl.calls"; then fail "nothing is installed for an unlisted repo"; fi

# A daemon asking for a JDK the workspace can't install fails, naming the file.
fresh "$key" "one|ORACLE|27"
run check
[ "$exit_code" -ne 0 ] || fail "an unsupported vendor fails the check"
case "$output" in *"gradle-daemon-jvm.properties"*"ORACLE"*) ;; *) fail "an unsupported vendor is named: $output" ;; esac

# Checking a workspace whose JDK version isn't installed names it and the command that fixes it.
fresh "$key" "one|ADOPTIUM|27"
run check
[ "$exit_code" -ne 0 ] || fail "a missing JDK fails the check"
case "$output" in *"Missing JDK 27"*"just ensure-workspace-requirements"*) ;; *) fail "a missing JDK is named with its fix: $output" ;; esac

# A tarball with entries escaping its folder, and a malformed release name, install nothing.
fresh "$key" "one|ADOPTIUM|27"
build jdk-27.0.1+1 30 "$key" escaping_tarball; publish_builds
run install-jdk 27
[ "$exit_code" -eq 3 ] || fail "an escaping tarball fails verification: $exit_code"
case "$output" in *"holds entries outside its folder"*) ;; *) fail "an escaping tarball is named: $output" ;; esac
[ ! -e "$sandbox/home/Library/Java/escaped" ] && [ ! -e "$sandbox/home/Library/escaped" ] || fail "nothing escapes"
fresh "$key" "one|ADOPTIUM|27"
printf '27 jdk-27.0.1+1/../../x %s\n' "$(( now - 30 * day ))" > "$sandbox/builds"; publish_builds
run install
[ "$exit_code" -ne 0 ] || fail "a malformed release name fails"
case "$output" in *"Skipping a malformed Adoptium build entry: jdk-27.0.1+1/../../x"*) ;; *) fail "a malformed release name is named: $output" ;; esac

# An interrupted JDK move's backups make the check refuse, saying how to recover.
fresh "$key" "one|ADOPTIUM|28" "two|ADOPTIUM|27"
mkdir -p "$sandbox/workspace/.workspace-run-state/jdk-move/one" && echo entry > "$sandbox/workspace/.workspace-run-state/jdk-move/one/gradle_gradle-daemon-jvm_properties.entry"
run check
[ "$exit_code" -ne 0 ] || fail "an interrupted move fails the check"
case "$output" in *"An interrupted JDK move left the repos on different JDK versions (one 28, two 27). Run \`just update-workspace\`: it first puts back what the move wrote, then carries on."*) ;; *) fail "an interrupted move says how to recover: $output" ;; esac

# Removing the JDKs nobody names keeps the newest build of the JDK version and removes the rest.
fresh "$key" "one|ADOPTIUM|27"
build jdk-25.0.2+10 300 "$key"; build jdk-27.0.1+1 30 "$key"; publish_builds
run install-jdk 25 && run install
# A Gradle daemon running on the JDK being removed: stopped, it records whether the JDK's folder was still there.
removed="$sandbox/home/Library/Java/JavaVirtualMachines/temurin-25.0.2+10.jdk"
printf '#!/bin/sh\ntrap '"'"'if [ -d "%s" ]; then echo before; else echo after; fi > "%s"; exit 0'"'"' TERM\nwhile :; do sleep 0.1; done\n' "$removed" "$sandbox/daemon-stopped" > "$removed/Contents/Home/bin/daemon"
chmod +x "$removed/Contents/Home/bin/daemon" && "$removed/Contents/Home/bin/daemon" org.gradle.launcher.daemon.bootstrap.GradleDaemon &
daemon=$!
sleep 1
run remove-unneeded-jdks
installed 27.0.1+1 || fail "the JDK version stays: $output"
if installed 25.0.2+10; then fail "a JDK no repo names is removed: $output"; fi
[ "$(cat "$sandbox/daemon-stopped" 2>/dev/null)" = before ] || fail "a Gradle daemon on a removed JDK is stopped before its folder goes: $(cat "$sandbox/daemon-stopped" 2>/dev/null) $output"
if kill -0 "$daemon" 2>/dev/null; then fail "a Gradle daemon on a removed JDK is stopped"; kill "$daemon"; fi
case "$output" in *"Stopping the Gradle daemons running on $removed before removing it"*) ;; *) fail "stopping the daemons is reported: $output" ;; esac

# A fresh workspace installs with no repos yet, then installs the JDK version once the repos are cloned.
fresh "$key"
build jdk-27.0.1+1 30 "$key"; publish_builds
run install
[ "$exit_code" -eq 0 ] || fail "installing before any repo is cloned: $output"
mkdir -p "$sandbox/workspace/one/gradle" && printf 'toolchainVendor=ADOPTIUM\ntoolchainVersion=27\n' > "$sandbox/workspace/one/gradle/gradle-daemon-jvm.properties"
modules="workspace one"
run install-jdk-version
installed 27.0.1+1 || fail "the JDK version is installed after cloning: $output"
workspace_script="$scripts/workspace.sh"
install_branch=$(sed -n '/^    install)$/,/^        ;;$/p' "$workspace_script")
clone_line=$(printf '%s\n' "$install_branch" | grep -n 'git clone' | cut -d: -f1)
jdk_line=$(printf '%s\n' "$install_branch" | grep -n 'ensure_workspace_requirements install-jdk-version' | cut -d: -f1)
[ -n "$clone_line" ] && [ -n "$jdk_line" ] && [ "$jdk_line" -gt "$clone_line" ] || fail "the workspace install installs the JDK version after cloning the repos"

if [ "$failures" -gt 0 ]; then
    echo "ensure-workspace-requirements.sh: $failures check(s) failed" >&2
    exit 1
fi
echo "ensure-workspace-requirements.sh: all checks passed"
