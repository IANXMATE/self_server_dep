#!/usr/bin/env bash
#
# Purpose : Install user-level application dependencies for self_server_dep.
# Target  : Ubuntu 24.04 LTS / 26.04 LTS (amd64 / arm64)
# Requires: bootstrap_ubuntu.sh has already completed.
#
# Default : Codex CLI + Python standard-library runtime checks.
# --web   : Add Flask and Waitress only when a custom HTTP interface is needed.
#
# No root privileges, no new system services, no application ports,
# no account login, and no credentials or packages stored in this repository.
# Install mode configures ~/.bashrc for future interactive Bash sessions.
#
set -Eeuo pipefail

# ========================== APPLICATION MANIFEST ==========================
readonly CODEX_INSTALL_URL='https://chatgpt.com/codex/install.sh'
readonly CODEX_BIN_DIR="$HOME/.local/bin"
readonly BASHRC="$HOME/.bashrc"
# Keep PATH idempotent when ~/.bashrc is sourced repeatedly.
readonly LEGACY_PATH_LINE='export PATH="$HOME/.local/bin:$PATH"'
readonly BASH_PATH_LINE='case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac'
readonly APP_DATA_DIR="$HOME/.local/share/self_server_dep"
readonly WEB_VENV="$APP_DATA_DIR/venv/web"
readonly -a WEB_PACKAGES=(
    Flask       # Optional application HTTP routes
    waitress    # Optional production WSGI server
)
# ======================== END APPLICATION MANIFEST ========================

readonly SCRIPT_NAME="${0##*/}"
MODE=install
WITH_WEB=0
INSTALLER_FILE=''
CODEX_PATH=''
WEB_READY=0
MISSING_WEB=()

log() {
    printf '[%s] [%s] %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$1" "$2" >&2
}

cleanup() {
    if [[ -n "$INSTALLER_FILE" ]]; then
        rm -f -- "$INSTALLER_FILE"
    fi
}

trap cleanup EXIT
trap 'rc=$?; log ERROR "Command failed at line ${LINENO} (exit ${rc})."; exit "$rc"' ERR

usage() {
    cat <<HELP
Usage: bash ${SCRIPT_NAME} [--web] [--list | --plan | --check]

  (no option)  Install missing Codex CLI and configure Bash PATH.
  --web        Also install Flask and Waitress in a user-local virtualenv.
  --list       Print the selected dependency manifest.
  --plan       Show installed/missing components; do not install.
  --check      Verify dependencies without installing; exit 3 if missing.
  -h, --help   Show help.

The default profile supports ServerChan3 or another hosted HTTP message
provider using Python urllib.request, sqlite3, subprocess and systemd.
The web profile is optional; it does not start or expose an HTTP service.
Only install mode updates ~/.bashrc; list, plan and check are read-only.

After installation, run: source ~/.bashrc
Authentication is separate: codex login --device-auth
HELP
}

parse_args() {
    local arg
    for arg in "$@"; do
        case "$arg" in
            --web) WITH_WEB=1 ;;
            --list|--plan|--check|-h|--help)
                if [[ "$MODE" != install ]]; then
                    log ERROR "Choose only one action."
                    exit 2
                fi
                MODE="$arg"
                ;;
            *)
                log ERROR "Unknown option: $arg"
                usage >&2
                exit 2
                ;;
        esac
    done
}

validate_host() {
    if (( EUID == 0 )); then
        log ERROR "Run as the normal server user (for example, ubuntu), not root."
        exit 1
    fi

    if [[ ! -r /etc/os-release ]]; then
        log ERROR "Unable to identify the operating system."
        exit 1
    fi

    # shellcheck disable=SC1091
    source /etc/os-release
    if [[ "${ID:-}" != ubuntu ]]; then
        log ERROR "Ubuntu is required."
        exit 1
    fi
    case "${VERSION_ID:-}" in
        24.04|26.04) ;;
        *) log ERROR "Unsupported Ubuntu version: ${VERSION_ID:-unknown}."; exit 1 ;;
    esac
    case "$(uname -m)" in
        x86_64|aarch64) ;;
        *) log ERROR "Unsupported architecture: $(uname -m)."; exit 1 ;;
    esac

    local tool
    for tool in curl python3 sh systemctl; do
        command -v "$tool" >/dev/null 2>&1 || {
            log ERROR "Missing prerequisite: $tool. Run bootstrap_ubuntu.sh first."
            exit 1
        }
    done
    if ! python3 -c 'import sqlite3, urllib.request, subprocess, ssl' >/dev/null 2>&1; then
        log ERROR "Required Python standard-library modules are unavailable."
        exit 1
    fi

    log INFO "Target: ${PRETTY_NAME:-Ubuntu} ($(uname -m))"
    log INFO "Python standard library and systemctl are available."
}

inspect_codex() {
    CODEX_PATH=''
    local candidate version
    candidate="$(command -v codex || true)"
    if [[ -z "$candidate" && -x "$CODEX_BIN_DIR/codex" ]]; then
        candidate="$CODEX_BIN_DIR/codex"
    fi
    if [[ -z "$candidate" ]]; then
        log INFO "MISSING    Codex CLI"
        return 0
    fi
    if ! version="$("$candidate" --version 2>&1)"; then
        log ERROR "Codex exists but is not functional: $candidate"
        log ERROR "$version"
        exit 1
    fi
    CODEX_PATH="$candidate"
    log INFO "INSTALLED  $version ($CODEX_PATH)"
}

install_codex() {
    log INFO "Downloading official Codex standalone installer."
    INSTALLER_FILE="$(mktemp -t self-server-codex.XXXXXXXX)"
    curl --fail --silent --show-error --location \
        --proto '=https' --proto-redir '=https' --tlsv1.2 \
        --connect-timeout 20 --retry 3 \
        --output "$INSTALLER_FILE" "$CODEX_INSTALL_URL"

    sh -n "$INSTALLER_FILE"
    log INFO "Installing Codex CLI as current user."
    CODEX_NON_INTERACTIVE=1 CODEX_INSTALL_DIR="$CODEX_BIN_DIR" \
        sh "$INSTALLER_FILE"

    inspect_codex
    if [[ -z "$CODEX_PATH" ]]; then
        log ERROR "Codex installation could not be verified."
        exit 1
    fi
}

configure_bash_path() {
    # Respect an existing exact configuration (including the earlier recipe).
    # Never source user configuration inside this installer.
    if [[ -e "$BASHRC" || -L "$BASHRC" ]]; then
        if [[ ! -f "$BASHRC" || ! -r "$BASHRC" ]]; then
            log ERROR "Cannot read Bash configuration: $BASHRC"
            exit 1
        fi
        if grep -Fxq -- "$BASH_PATH_LINE" "$BASHRC" || \
           grep -Fxq -- "$LEGACY_PATH_LINE" "$BASHRC"; then
            log INFO "Bash PATH is already configured: $BASHRC"
            return 0
        fi
    fi

    printf '\n# User-local tools (self_server_dep)\n%s\n' "$BASH_PATH_LINE" >> "$BASHRC"
    log INFO "Configured user-local tools on PATH in $BASHRC"
}

inspect_web() {
    MISSING_WEB=()
    local pkg version
    for pkg in "${WEB_PACKAGES[@]}"; do
        if [[ -x "$WEB_VENV/bin/python" ]] && \
            version="$("$WEB_VENV/bin/python" -c \
                'import importlib.metadata as m, sys; print(m.version(sys.argv[1]))' \
                "$pkg" 2>/dev/null)"; then
            log INFO "INSTALLED  $pkg $version"
        else
            MISSING_WEB+=("$pkg")
            log INFO "MISSING    $pkg (web profile)"
        fi
    done
    WEB_READY=0
    if (( ${#MISSING_WEB[@]} == 0 )); then
        if ! "$WEB_VENV/bin/python" -m pip check >/dev/null 2>&1; then
            log ERROR "The existing web virtualenv has inconsistent dependencies."
            exit 1
        fi
        WEB_READY=1
    fi
}

install_web() {
    if [[ ! -x "$WEB_VENV/bin/python" ]]; then
        log INFO "Creating user-local web virtualenv: $WEB_VENV"
        python3 -m venv "$WEB_VENV"
    fi
    log INFO "Installing missing web packages: ${MISSING_WEB[*]}"
    "$WEB_VENV/bin/python" -m pip --disable-pip-version-check --no-input \
        install "${MISSING_WEB[@]}"
    inspect_web
    if (( WEB_READY != 1 )); then
        log ERROR "Web profile installation could not be verified."
        exit 1
    fi
}

main() {
    parse_args "$@"
    case "$MODE" in
        -h|--help) usage; return 0 ;;
        --list)
            printf '%s\n' 'codex-cli (official standalone installer)'
            if (( WITH_WEB )); then
                printf '%s\n' "${WEB_PACKAGES[@]}"
            fi
            return 0
            ;;
    esac

    # The PATH change is local to this script and its subprocesses.
    export PATH="$CODEX_BIN_DIR:$PATH"
    validate_host
    inspect_codex
    if (( WITH_WEB )); then inspect_web; fi

    if [[ "$MODE" == --plan ]]; then
        log INFO "Read-only plan complete; no installation performed."
        return 0
    fi

    if [[ "$MODE" == --check ]]; then
        if [[ -z "$CODEX_PATH" ]] || (( WITH_WEB && !WEB_READY )); then
            log WARN "Required application components are missing."
            exit 3
        fi
        log INFO "Selected dependencies are ready."
        return 0
    fi

    if [[ -z "$CODEX_PATH" ]]; then install_codex; fi
    if (( WITH_WEB && !WEB_READY )); then install_web; fi

    # Reconcile PATH even when every component is already installed.
    # This is deliberately after all read-only action branches.
    configure_bash_path

    log INFO "Selected application dependencies are ready."
    printf '\nCodex binary: %s\n' "$CODEX_PATH"
    printf 'Refresh the CURRENT terminal before using codex:\n  source ~/.bashrc\n'
    printf 'Manual account setup (if not logged in):\n  %q login --device-auth\n' "$CODEX_PATH"
    if (( WITH_WEB )); then
        printf 'Web Python: %s/bin/python\n' "$WEB_VENV"
    fi
}

main "$@"
