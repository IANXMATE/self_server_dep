#!/usr/bin/env bash
#
# Purpose : Bootstrap a minimal Ubuntu server for Git-based Python projects.
# Target  : Ubuntu 24.04 LTS / 26.04 LTS
# Usage   : bash bootstrap_ubuntu.sh [--list | --plan | --check]
#
# Policy:
#   - Keep the package manifest below as the single source of truth.
#   - Install missing packages only, with required dependencies.
#   - Never perform a full system upgrade or remove existing packages.
#   - Leave APT sources, SSH, firewall and application configuration untouched.
#   - Application dependencies belong in the respective project.
#
set -Eeuo pipefail

# ========================= PACKAGE MANIFEST =========================
readonly -a REQUIRED_PACKAGES=(
    ca-certificates     # HTTPS/TLS certificate validation
    curl                # HTTP(S) downloads and API requests
    git                 # Source control and repository cloning
    python3             # Python runtime
    python3-venv        # Project-local Python dependencies (including pip)
)
# ======================= END PACKAGE MANIFEST =======================

readonly SCRIPT_NAME="${0##*/}"
readonly -a APT_OPTIONS=(
    -o Acquire::Retries=3
    -o DPkg::Lock::Timeout=120
)
MISSING_PACKAGES=()

log() {
    printf '[%s] [%s] %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$1" "$2" >&2
}

trap 'rc=$?; log ERROR "Command failed at line ${LINENO} (exit ${rc})."; exit "$rc"' ERR

usage() {
    cat <<HELP
Usage: bash ${SCRIPT_NAME} [OPTION]

  (no option)     Install missing required packages.
  --list          Print the package manifest (one package per line).
  --plan          Show installed/missing packages without making changes.
  --check         Check package completeness without making changes.
  -h, --help      Show this help.

Exit status:
  0   Success (or a completed read-only plan).
  1   Unsupported environment or verification failure.
  2   Invalid arguments.
  3   Required packages missing (--check).
  Other nonzero values may be returned by failed system commands.
HELP
}

validate_system() {
    if [[ ! -r /etc/os-release ]]; then
        log ERROR "Unable to identify the operating system."
        exit 1
    fi

    # shellcheck disable=SC1091
    source /etc/os-release

    if [[ "${ID:-}" != ubuntu ]]; then
        log ERROR "Ubuntu is required; found: ${PRETTY_NAME:-unknown}."
        exit 1
    fi

    case "${VERSION_ID:-}" in
        24.04|26.04) ;;
        *)
            log ERROR "Unsupported Ubuntu version: ${VERSION_ID:-unknown}."
            exit 1
            ;;
    esac

    command -v dpkg-query >/dev/null 2>&1 || {
        log ERROR "dpkg-query is required."
        exit 1
    }

    log INFO "Target: ${PRETTY_NAME:-Ubuntu} ($(uname -m))"
}

is_installed() {
    local status
    status="$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null)" || return 1
    [[ "$status" == installed ]]
}

inspect_packages() {
    local pkg
    MISSING_PACKAGES=()

    for pkg in "${REQUIRED_PACKAGES[@]}"; do
        if is_installed "$pkg"; then
            log INFO "INSTALLED  $pkg"
        else
            log INFO "MISSING    $pkg"
            MISSING_PACKAGES+=("$pkg")
        fi
    done
}

install_packages() {
    local -a privilege=()

    command -v apt-get >/dev/null 2>&1 || {
        log ERROR "apt-get is required."
        exit 1
    }

    if (( EUID != 0 )); then
        command -v sudo >/dev/null 2>&1 || {
            log ERROR "Installation requires sudo or root privileges."
            exit 1
        }
        privilege=(sudo)
        sudo -v
    fi

    log INFO "Refreshing package index."
    "${privilege[@]}" apt-get "${APT_OPTIONS[@]}" \
        -o APT::Update::Error-Mode=any update

    log INFO "Installing: ${MISSING_PACKAGES[*]}"
    "${privilege[@]}" env DEBIAN_FRONTEND=noninteractive \
        apt-get "${APT_OPTIONS[@]}" install \
        --yes --no-install-recommends --no-remove \
        "${MISSING_PACKAGES[@]}"

    log INFO "Verifying required packages."
    inspect_packages

    if (( ${#MISSING_PACKAGES[@]} > 0 )); then
        log ERROR "Verification failed: ${MISSING_PACKAGES[*]}"
        exit 1
    fi
}

main() {
    if (( $# > 1 )); then
        usage >&2
        exit 2
    fi

    local mode="${1:-install}"

    case "$mode" in
        -h|--help) usage; return 0 ;;
        --list) printf '%s\n' "${REQUIRED_PACKAGES[@]}"; return 0 ;;
        install|--plan|--check) ;;
        *)
            log ERROR "Unknown option: $mode"
            usage >&2
            exit 2
            ;;
    esac

    validate_system
    inspect_packages

    if (( ${#MISSING_PACKAGES[@]} == 0 )); then
        log INFO "All required packages are installed. Nothing to do."
        return 0
    fi

    case "$mode" in
        --plan)
            log INFO "Would install: ${MISSING_PACKAGES[*]}"
            log INFO "Read-only plan complete; no changes made."
            ;;
        --check)
            log WARN "Missing: ${MISSING_PACKAGES[*]}"
            exit 3
            ;;
        install)
            install_packages
            log INFO "Bootstrap complete."
            ;;
    esac
}

main "$@"
