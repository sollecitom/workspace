#!/usr/bin/env bash
set -euo pipefail

mode="${1:-install}"
# The pipeline's module list, as the justfile passes it: the repos whose JDK version is installed, checked and moved.
modules="${2:-}"
# install and update-java take the flags of a JDK install after the module list (parse_jdk_install_flags); install-jdk takes the JDK major to install.
export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1
export HOMEBREW_NO_ENV_HINTS=1
workspace_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
holds_file="$workspace_root/policy/version-holds.txt"
source "$workspace_root/scripts/jdk-version.sh"
source "$workspace_root/scripts/jdk-installs.sh"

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
    # In UTC, as every other date in the policy files is read.
    today="$(date -u +%F)"

    while read -r kind hold_name hold_version until reason; do
        # A jdk hold has a shape of its own, read by jdk_hold (jdk-version.sh).
        [ "$kind" != jdk ] || continue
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
    brew_formula gnupg
}

ensure_temurin() {
    echo "Ensuring Temurin JDK is installed via Homebrew..."
    brew_cask temurin
    echo "Installed JDK version:"
    /usr/libexec/java_home -V 2>&1
}

require_module_list() {
    if [ -z "$modules" ]; then
        echo "Missing the module list: run this through the justfile, which passes it" >&2
        exit 1
    fi
}

# Installs the JDK version the listed repos name; nothing before any is cloned.
ensure_workspace_jdk() {
    local version status

    require_module_list
    version=$(workspace_jdk_version "$modules") || exit 1
    [ -n "$version" ] || return 0
    echo "Ensuring JDK $version, the listed repos' JDK version, is installed..."
    install_workspace_jdk "$version" && status=0 || status=$?
    if [ "$status" -eq "$jdk_source_unreachable" ] && [ -n "$(installed_jdk_releases "$version")" ]; then
        echo "Warning: Adoptium or GitHub can't be read (see above), so a newer build of JDK $version can't be looked for; carrying on with the installed $(installed_jdk_releases "$version" | tail -n 1)" >&2
        return 0
    fi
    [ "$status" -eq 0 ] || exit "$status"
}

verify_workspace_jdk_installed() {
    local version

    require_module_list
    version=$(workspace_jdk_version "$modules") || exit 1
    [ -n "$version" ] || return 0
    verify_workspace_jdk "$version" || exit 1
}

remove_workspace_jdks_nobody_names() {
    local version

    require_module_list
    version=$(workspace_jdk_version "$modules") || exit 1
    [ -n "$version" ] || return 0
    remove_unneeded_workspace_jdks "$version"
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

case "$mode" in
    install|update-java) [ "$#" -le 2 ] || parse_jdk_install_flags "${@:3}" ;;
esac
require_homebrew

case "$mode" in
    install|update)
        ensure_workspace_cli_tools
        ensure_temurin
        ensure_workspace_jdk
        verify_runtime_requirements
        ;;
    update-java)
        ensure_temurin
        ensure_workspace_jdk
        ;;
    install-jdk-version)
        ensure_workspace_jdk
        ;;
    install-jdk)
        # A JDK move's candidate, beside the current JDK version.
        install_workspace_jdk "${3:?missing the JDK major to install}" || exit
        ;;
    remove-unneeded-jdks)
        remove_workspace_jdks_nobody_names
        ;;
    check)
        verify_runtime_requirements
        verify_workspace_jdk_installed
        require_command just "Just"
        require_command jq "jq"
        ;;
    *)
        echo "Unknown mode: $mode" >&2
        exit 1
        ;;
esac
