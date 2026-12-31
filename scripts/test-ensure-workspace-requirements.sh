#!/usr/bin/env bash
# Checks that the workspace requirements install, and verify, the listed repos' JDK version: from Adoptium, verified by signature against the pinned key, through
# stub Homebrew, curl and gpg, with real tarballs.
set -uo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
failures=0
day=$(( 24 * 60 * 60 ))
now=$(date -u +%s)
key="0123456789ABCDEF0123456789ABCDEF01234567"

fail() { echo "FAILED: $1" >&2; failures=$(( failures + 1 )); }

# A workspace whose listed repos name the given "repo|vendor|version" daemons, a Homebrew holding the shell's Temurin, a key server serving the given key, and
# no JDK installed.
fresh() {
    local served_key="$1" entry repo vendor version
    shift
    rm -rf "$sandbox/workspace" "$sandbox/shims" "$sandbox/home" "$sandbox/served" && mkdir -p "$sandbox/workspace/scripts" "$sandbox/workspace/policy" "$sandbox/shims" "$sandbox/home" "$sandbox/served"
    cp "$scripts/ensure-workspace-requirements.sh" "$scripts/jdk-version.sh" "$scripts/jdk-installs.sh" "$sandbox/workspace/scripts/"
    printf '# the pinned key\n%s\n' "$key" > "$sandbox/workspace/policy/jdk-signing-key.txt"
    modules="workspace"
    for entry in "$@"; do
        IFS='|' read -r repo vendor version <<< "$entry"
        mkdir -p "$sandbox/workspace/$repo/gradle"
        printf 'toolchainVendor=%s\ntoolchainVersion=%s\n' "$vendor" "$version" > "$sandbox/workspace/$repo/gradle/gradle-daemon-jvm.properties"
        [ "$repo" = facts ] || modules="$modules $repo"
    done
    printf 'KEY %s\n' "$served_key" > "$sandbox/served/key.asc"
    : > "$sandbox/routes" && : > "$sandbox/brew.calls" && : > "$sandbox/curl.calls"
    route '*keyserver.ubuntu.com*'"$key"'*' "$sandbox/served/key.asc"
    stubs
}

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
    # curl: the routed file for the URL, written where -o says or to stdout; an unrouted URL fails as a 404 would.
    cat > "$sandbox/shims/curl" <<SHIM
#!/usr/bin/env bash
out="" url=""
while [ "\$#" -gt 0 ]; do
    case "\$1" in -o) out="\$2"; shift ;; --proto) shift ;; -*) ;; *) url="\$1" ;; esac
    shift
done
echo "\$url" >> "$sandbox/curl.calls"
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

# A JDK build Adoptium lists for a major, published this many days ago, with a signature by the given key and a tarball made by the given function.
build() {
    local release="$1"
    local age_days="$2"
    local signer="$3"
    local tarball_maker="${4:-jdk_tarball}"
    local major file

    major=$(printf '%s' "$release" | sed -E 's/^jdk-([0-9]+).*/\1/')
    file="OpenJDK${major}U-jdk_${release#jdk-}.tar.gz"
    "$tarball_maker" "$release" "$sandbox/served/$file"
    printf 'signed by %s\n' "$signer" > "$sandbox/served/$file.sig"
    route "*/temurin$major-binaries/releases/download/*/$file" "$sandbox/served/$file"
    route "*/temurin$major-binaries/releases/download/*/$file.sig" "$sandbox/served/$file.sig"
    printf '%s %s %s\n' "$major" "$release" "$(( now - age_days * day ))" >> "$sandbox/builds"
}

# Adoptium's assets endpoint for each major, newest first, from the builds declared.
publish_builds() {
    local major

    for major in $(awk '{ print $1 }' "$sandbox/builds" | sort -u); do
        awk -v major="$major" '$1 == major' "$sandbox/builds" | sort -k3 -nr | while read -r _ release published; do
            jq -n --arg release "$release" --argjson published "$published" --arg major "$major" \
                '{release_name: $release, binaries: [{updated_at: ($published | todate), package: {link: ("https://github.com/adoptium/temurin\($major)-binaries/releases/download/x/OpenJDK\($major)U-jdk_\($release | ltrimstr("jdk-")).tar.gz"), signature_link: ("https://github.com/adoptium/temurin\($major)-binaries/releases/download/x/OpenJDK\($major)U-jdk_\($release | ltrimstr("jdk-")).tar.gz.sig")}}]}'
        done | jq -s . > "$sandbox/served/builds-$major.json"
        route "*/assets/feature_releases/$major/ga*" "$sandbox/served/builds-$major.json"
    done
}

jdk_tarball() {
    local release="$1"
    local tarball="$2"
    local folder="$sandbox/tarball-source"

    rm -rf "$folder" && mkdir -p "$folder/$release/Contents/Home/bin"
    printf '#!/bin/sh\necho %s\n' "$release" > "$folder/$release/Contents/Home/bin/java" && chmod +x "$folder/$release/Contents/Home/bin/java"
    tar -czf "$tarball" -C "$folder" "$release"
}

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

# Installing installs the listed repos' JDK version from Adoptium, verified against the pinned key, and checking then passes.
fresh "$key" "one|ADOPTIUM|27" "two|ADOPTIUM|27"; : > "$sandbox/builds"
build jdk-27.0.1+1 30 "$key"; publish_builds
run install
[ "$exit_code" -eq 0 ] || fail "installing: $output"
installed 27.0.1+1 || fail "the JDK version is installed: $output"
grep -q "signing-key=$key" "$sandbox/workspace/.workspace-run-state/jdk-installs/jdk-27.0.1+1.marker" || fail "the install's marker names the key that verified it"
grep -Eqx '(install|upgrade) gnupg' "$sandbox/brew.calls" || fail "gnupg joins the workspace's formulae: $(cat "$sandbox/brew.calls")"
if grep -q 'temurin@' "$sandbox/brew.calls"; then fail "no temurin@<major> cask is installed: $(cat "$sandbox/brew.calls")"; fi
run check
[ "$exit_code" -eq 0 ] || fail "an installed JDK version passes the check: $output"

# Installing again downloads nothing.
: > "$sandbox/curl.calls"
run install
if grep -q 'tar.gz' "$sandbox/curl.calls"; then fail "an installed build isn't downloaded again"; fi

# A bad signature installs nothing, naming the file.
fresh "$key" "one|ADOPTIUM|27"; : > "$sandbox/builds"
build jdk-27.0.1+1 30 "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF"; publish_builds
run install
[ "$exit_code" -ne 0 ] || fail "a bad signature fails the install"
case "$output" in *"OpenJDK27U-jdk_27.0.1+1.tar.gz doesn't verify against the pinned JDK signing key"*) ;; *) fail "a bad signature names the file: $output" ;; esac
if installed 27.0.1+1; then fail "a bad signature installs nothing"; fi

# A key server serving another key installs nothing.
fresh "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF" "one|ADOPTIUM|27"; : > "$sandbox/builds"
build jdk-27.0.1+1 30 "$key"; publish_builds
run install
[ "$exit_code" -ne 0 ] && ! installed 27.0.1+1 || fail "a key other than the pinned one installs nothing: $output"

# A build younger than the minimum release age is held back, and the previous patch is installed.
fresh "$key" "one|ADOPTIUM|27"; : > "$sandbox/builds"
build jdk-27.0.1+1 30 "$key"; build jdk-27.0.2+3 2 "$key"; publish_builds
run install
installed 27.0.1+1 || fail "the previous patch is installed: $output"
if installed 27.0.2+3; then fail "a young build is held back"; fi
case "$output" in *"Holding back JDK build jdk-27.0.2+3 until "*) ;; *) fail "a young build is reported: $output" ;; esac

# An unexpired override installs a young build.
fresh "$key" "one|ADOPTIUM|27"; : > "$sandbox/builds"
build jdk-27.0.1+1 30 "$key"; build jdk-27.0.2+3 2 "$key"; publish_builds
printf 'jdk 27 jdk-27.0.2+3 2999-01-01 the owner moves now\n' > "$sandbox/workspace/policy/release-age-overrides.txt"
run install
installed 27.0.2+3 || fail "an override installs a young build: $output"

# Listed repos naming different JDK versions are refused, naming each, and nothing is installed.
fresh "$key" "one|ADOPTIUM|27" "two|ADOPTIUM|25"; : > "$sandbox/builds"
build jdk-27.0.1+1 30 "$key"; publish_builds
run install
[ "$exit_code" -ne 0 ] || fail "different JDK versions fail"
case "$output" in *"one 27, two 25"*"Fix these files by hand"*) ;; *) fail "different JDK versions are named, with what fixes them: $output" ;; esac

# A repo left out of the module list (facts) is neither checked nor installed for.
fresh "$key" "one|ADOPTIUM|27" "facts|ADOPTIUM|25"; : > "$sandbox/builds"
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
fresh "$key" "one|ADOPTIUM|27"; : > "$sandbox/builds"
build jdk-27.0.1+1 30 "$key" escaping_tarball; publish_builds
run install
[ "$exit_code" -ne 0 ] || fail "an escaping tarball fails"
case "$output" in *"holds entries outside its folder"*) ;; *) fail "an escaping tarball is named: $output" ;; esac
[ ! -e "$sandbox/home/Library/Java/escaped" ] && [ ! -e "$sandbox/home/Library/escaped" ] || fail "nothing escapes"
fresh "$key" "one|ADOPTIUM|27"; : > "$sandbox/builds"
printf '27 jdk-27.0.1+1/../../x %s\n' "$(( now - 30 * day ))" > "$sandbox/builds"; publish_builds
run install
[ "$exit_code" -ne 0 ] || fail "a malformed release name fails"
case "$output" in *"Skipping a malformed Adoptium build entry: jdk-27.0.1+1/../../x"*) ;; *) fail "a malformed release name is named: $output" ;; esac

# An interrupted JDK move's backups make the check refuse, saying how to recover.
fresh "$key" "one|ADOPTIUM|28" "two|ADOPTIUM|27"
mkdir -p "$sandbox/workspace/.workspace-run-state/jdk-move/one" && echo entry > "$sandbox/workspace/.workspace-run-state/jdk-move/one/gradle_gradle-daemon-jvm.properties.entry"
run check
[ "$exit_code" -ne 0 ] || fail "an interrupted move fails the check"
case "$output" in *"An interrupted JDK move left the repos on different JDK versions (one 28, two 27). Run \`just update-workspace\`: it first puts back what the move wrote, then carries on."*) ;; *) fail "an interrupted move says how to recover: $output" ;; esac

# Removing the JDKs nobody names keeps the newest build of the JDK version and removes the rest.
fresh "$key" "one|ADOPTIUM|27"; : > "$sandbox/builds"
build jdk-25.0.2+10 300 "$key"; build jdk-27.0.1+1 30 "$key"; publish_builds
run install-jdk 25 && run install
run remove-unneeded-jdks
installed 27.0.1+1 || fail "the JDK version stays: $output"
if installed 25.0.2+10; then fail "a JDK no repo names is removed: $output"; fi

# A fresh workspace installs with no repos yet, then installs the JDK version once the repos are cloned.
fresh "$key"; : > "$sandbox/builds"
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
