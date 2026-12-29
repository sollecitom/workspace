#!/usr/bin/env bash
set -euo pipefail

mode="${1:-install}"
export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1
export HOMEBREW_NO_ENV_HINTS=1
workspace_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
holds_file="$workspace_root/policy/version-holds.txt"

require_command() {
    local command_name="$1"
    local description="$2"

    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "Missing required command: $description ($command_name)" >&2
        exit 1
    fi
}

require_homebrew() {
    if ! command -v brew >/dev/null 2>&1; then
        echo "Homebrew is required for workspace bootstrap and Temurin management." >&2
        echo "Install Homebrew first, then rerun the workspace command." >&2
        exit 1
    fi
}

candidate_version() {
    local kind="$1"
    local name="$2"

    if [ "$kind" = "cask" ]; then
        brew info --cask --json=v2 "$name" | jq -r '.casks[0].version'
    else
        brew info --json=v2 "$name" | jq -r '.formulae[0].versions.stable'
    fi
}

is_held() {
    local name="$1"
    local version="$2"
    local today
    local kind hold_name hold_version until reason

    [ -f "$holds_file" ] || return 1
    today="$(date +%F)"

    while read -r kind hold_name hold_version until reason; do
        if ! [[ "$until" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || [ -z "$reason" ]; then
            echo "Malformed line in $holds_file: '$kind $hold_name $hold_version $until $reason' (expected: kind name version YYYY-MM-DD reason)" >&2
            exit 1
        fi
        [ "$kind" = "brew" ] && [ "$hold_name" = "$name" ] || continue
        case "$version" in
            "$hold_version" | "$hold_version"[.,_-]*) ;;
            *) continue ;;
        esac
        if [[ "$today" > "$until" ]]; then
            echo "Hold on $name $hold_version expired on $until; upgrading. Remove it from $holds_file."
            continue
        fi
        echo "Holding $name $version until $until ($reason)."
        return 0
    done < <(grep -Ev '^[[:space:]]*(#|$)' "$holds_file")

    return 1
}

brew_formula() {
    local formula="$1"

    if brew list --formula "$formula" >/dev/null 2>&1; then
        is_held "$formula" "$(candidate_version formula "$formula")" || brew upgrade "$formula"
    else
        brew install "$formula"
    fi
}

brew_cask() {
    local cask="$1"

    if brew list --cask "$cask" >/dev/null 2>&1; then
        is_held "$cask" "$(candidate_version cask "$cask")" || brew upgrade --cask "$cask"
    else
        brew install --cask "$cask"
    fi
}

ensure_workspace_cli_tools() {
    echo "Ensuring workspace CLI tools are installed..."
    brew_formula just
    brew_formula jq
}

ensure_temurin() {
    echo "Ensuring Temurin JDK is installed via Homebrew..."
    brew_cask temurin
    echo "Installed JDK version:"
    /usr/libexec/java_home -V 2>&1
}

# The Homebrew cask of each JDK a repo's Gradle daemon asks for, once each. Homebrew checks a cask's download against the
# cask's SHA-256 before installing it, while Gradle checks nothing when it downloads a daemon JDK, so every repo turns
# Gradle's download off and the workspace installs these instead.
daemon_jdk_casks() {
    local properties vendor version

    for properties in "$workspace_root"/*/gradle/gradle-daemon-jvm.properties; do
        [ -f "$properties" ] || continue
        vendor=$(sed -n 's/^toolchainVendor=//p' "$properties")
        version=$(sed -n 's/^toolchainVersion=//p' "$properties")
        if [ "$vendor" != ADOPTIUM ] || ! [[ "$version" =~ ^[0-9]+$ ]]; then
            echo "$properties asks for a daemon JDK the workspace can't install: vendor '$vendor', version '$version' (expected ADOPTIUM and a major version)" >&2
            exit 1
        fi
        echo "temurin@$version"
    done | sort -u
}

ensure_daemon_jdks() {
    local casks cask

    casks=$(daemon_jdk_casks)
    echo "Ensuring the Gradle daemons' JDKs are installed via Homebrew..."
    for cask in $casks; do
        brew_cask "$cask"
    done
}

verify_daemon_jdks() {
    local casks installed cask

    casks=$(daemon_jdk_casks)
    installed=$(brew list --cask -1)
    for cask in $casks; do
        if ! printf '%s\n' "$installed" | grep -Fxq "$cask"; then
            echo "Missing the Gradle daemon's JDK, Homebrew cask $cask: the workspace takes daemon JDKs only from Homebrew casks, whose downloads Homebrew checks, so a JDK installed another way doesn't count. Run: just ensure-workspace-requirements" >&2
            exit 1
        fi
    done
}

verify_runtime_requirements() {
    require_command bash "Bash"
    require_command git "Git"
    require_command curl "curl"
    require_command docker "Docker"

    if ! docker buildx version >/dev/null 2>&1; then
        echo "Docker buildx is required by workspace base-image resolution." >&2
        exit 1
    fi
}

require_homebrew

case "$mode" in
    install|update)
        ensure_workspace_cli_tools
        ensure_temurin
        ensure_daemon_jdks
        verify_runtime_requirements
        ;;
    update-java)
        ensure_temurin
        ensure_daemon_jdks
        ;;
    install-daemon-jdks)
        ensure_daemon_jdks
        ;;
    check)
        verify_runtime_requirements
        verify_daemon_jdks
        require_command just "Just"
        require_command jq "jq"
        ;;
    *)
        echo "Unknown mode: $mode" >&2
        exit 1
        ;;
esac
