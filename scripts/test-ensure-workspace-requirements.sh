#!/usr/bin/env bash
# Checks that the workspace requirements install, and verify, the JDK each repo's Gradle daemon asks for, through a stub
# Homebrew that records what it is asked to do.
set -uo pipefail

script="$(cd "$(dirname "$0")" && pwd)/ensure-workspace-requirements.sh"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
failures=0

fail() { echo "FAILED: $1" >&2; failures=$(( failures + 1 )); }

# A workspace whose repos' daemons ask for the given "vendor|version" pairs, and a Homebrew holding the given casks.
fresh() {
    local installed="$1" repo=0 pair vendor version
    shift
    rm -rf "$sandbox/workspace" "$sandbox/shims" && mkdir -p "$sandbox/workspace/scripts" "$sandbox/shims"
    cp "$script" "$sandbox/workspace/scripts/"
    for pair in "$@"; do
        IFS='|' read -r vendor version <<< "$pair"
        repo=$(( repo + 1 ))
        mkdir -p "$sandbox/workspace/repo$repo/gradle"
        printf 'toolchainVendor=%s\ntoolchainVersion=%s\n' "$vendor" "$version" > "$sandbox/workspace/repo$repo/gradle/gradle-daemon-jvm.properties"
    done
    : > "$sandbox/brew.calls"
    cat > "$sandbox/shims/brew" <<SHIM
#!/usr/bin/env bash
echo "\$*" >> "$sandbox/brew.calls"
case "\$*" in
    "list --cask -1") printf '%s\n' $installed ;;
    "list --cask "*) for cask in $installed; do [ "\$cask" = "\$3" ] && exit 0; done; exit 1 ;;
    "info --cask"*) echo '{"casks":[{"version":"1"}]}' ;;
esac
SHIM
    for tool in brew docker just jq curl git; do
        [ "$tool" = brew ] || printf '#!/usr/bin/env bash\nexit 0\n' > "$sandbox/shims/$tool"
        chmod +x "$sandbox/shims/$tool"
    done
}

run() {
    output=$( PATH="$sandbox/shims:$PATH" bash "$sandbox/workspace/scripts/ensure-workspace-requirements.sh" "$1" 2>&1 )
    exit_code=$?
}

# Checking a workspace whose daemon JDK is missing fails, naming the cask and what to run.
fresh "temurin" "ADOPTIUM|25"; run check
[ "$exit_code" -ne 0 ] || fail "a missing daemon JDK fails the check"
case "$output" in *"temurin@25"*"just ensure-workspace-requirements"*) ;; *) fail "a missing daemon JDK is named: $output" ;; esac

# Checking passes once the cask is installed.
fresh "temurin temurin@25" "ADOPTIUM|25" "ADOPTIUM|25"; run check
[ "$exit_code" -eq 0 ] || fail "an installed daemon JDK passes the check: $output"

# Installing asks Homebrew for each daemon JDK once, however many repos ask for it.
fresh "temurin" "ADOPTIUM|25" "ADOPTIUM|25" "ADOPTIUM|26"; run install
[ "$exit_code" -eq 0 ] || fail "installing: $output"
[ "$(grep -c '^install --cask temurin@25$' "$sandbox/brew.calls")" -eq 1 ] || fail "temurin@25 is installed once: $(cat "$sandbox/brew.calls")"
[ "$(grep -c '^install --cask temurin@26$' "$sandbox/brew.calls")" -eq 1 ] || fail "temurin@26 is installed once"

# A fresh workspace installs with no repos yet, then installs the daemons' JDKs once the repos are cloned.
fresh "temurin"; run install
[ "$exit_code" -eq 0 ] || fail "installing before any repo is cloned: $output"
mkdir -p "$sandbox/workspace/repo1/gradle" && printf 'toolchainVendor=ADOPTIUM\ntoolchainVersion=25\n' > "$sandbox/workspace/repo1/gradle/gradle-daemon-jvm.properties"
run install-daemon-jdks
[ "$exit_code" -eq 0 ] || fail "installing the daemon JDKs after cloning: $output"
grep -qx 'install --cask temurin@25' "$sandbox/brew.calls" || fail "the daemon JDK is installed after cloning: $(cat "$sandbox/brew.calls")"
workspace_script="$(dirname "$script")/workspace.sh"
install_branch=$(sed -n '/^    install)$/,/^        ;;$/p' "$workspace_script")
clone_line=$(printf '%s\n' "$install_branch" | grep -n 'git clone' | cut -d: -f1)
daemon_line=$(printf '%s\n' "$install_branch" | grep -n 'ensure_workspace_requirements install-daemon-jdks' | cut -d: -f1)
[ -n "$clone_line" ] && [ -n "$daemon_line" ] && [ "$daemon_line" -gt "$clone_line" ] || fail "the workspace install installs the daemon JDKs after cloning the repos"

# A daemon asking for a JDK no cask provides fails, naming the file.
fresh "temurin" "ORACLE|25"; run check
[ "$exit_code" -ne 0 ] || fail "an unsupported vendor fails the check"
case "$output" in *"gradle-daemon-jvm.properties"*"ORACLE"*) ;; *) fail "an unsupported vendor is named: $output" ;; esac

if [ "$failures" -gt 0 ]; then
    echo "ensure-workspace-requirements.sh: $failures check(s) failed" >&2
    exit 1
fi
echo "ensure-workspace-requirements.sh: all checks passed"
