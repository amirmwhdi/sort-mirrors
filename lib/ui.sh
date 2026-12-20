#!/bin/bash
# Messages, questions and privileges.
#
# Reads: ASSUME_YES (1 to answer yes to every question), ROOT (test root, see sort-mirrors.sh)

log()   { printf '%s\n' "$*" >&2; }
warn()  { printf 'WARN: %s\n' "$*" >&2; }
error() { printf 'ERROR: %s\n' "$*" >&2; }

# Runs a command as root. Inside a test root, no privileges are needed.
as_root() {
    if [ "$EUID" -eq 0 ] || [ -n "$ROOT" ]; then
        "$@"
    else
        sudo "$@"
    fi
}

require_commands() {
    local cmd missing=()
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if [ "${#missing[@]}" -gt 0 ]; then
        error "Missing required commands: ${missing[*]}"
        return 1
    fi
}

confirm() {
    local answer=""
    [ "$ASSUME_YES" -eq 1 ] && return 0
    printf '%s (y/n) ' "$1" >&2
    read -r answer || log ""
    [[ "$answer" == [yY] || "$answer" == [yY][eE][sS] ]]
}
