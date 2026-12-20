#!/bin/bash
# Finds the fastest package mirrors and applies them to the system.

set -uo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
MODULE_DIR="$SCRIPT_DIR/dep"

ASSUME_YES=0
DRY_RUN=0
ACTION="update"
RESTORE_ID=""
TARGET=""

usage() {
    cat << 'EOF'
Usage: ./sort-mirrors.sh [OPTION]...

Finds the fastest package mirrors for this system and applies them.

Options:
  -n, --dry-run         show what would change, without changing anything
  -y, --yes             do not ask for confirmation
      --target NAME     CachyOS only: cachyos, arch or both
      --list-backups    list the available backups
      --restore [ID]    restore a backup (default: the newest one)
  -h, --help            show this help

Exit status is 0 on success (also if you decline the changes) and 1 on failure.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        -n|--dry-run) DRY_RUN=1 ;;
        -y|--yes) ASSUME_YES=1 ;;
        --target)
            TARGET="${2:-}"
            case "$TARGET" in
                cachyos|arch|both) shift ;;
                *) echo "ERROR: --target must be cachyos, arch or both." >&2; exit 1 ;;
            esac
            ;;
        --list-backups) ACTION="list" ;;
        --restore)
            ACTION="restore"
            if [[ "${2:-}" == [0-9]* ]]; then
                RESTORE_ID="$2"
                shift
            fi
            ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

for module in common apt ubuntu debian arch cachyos; do
    # shellcheck source=/dev/null
    if ! source "$MODULE_DIR/$module.sh"; then
        echo "ERROR: Could not load $MODULE_DIR/$module.sh" >&2
        exit 1
    fi
done

WORK_DIR=$(mktemp -d) || exit 1
trap 'rm -rf -- "$WORK_DIR"' EXIT
trap 'exit 130' INT TERM

case "$ACTION" in
    list) list_backups; exit 0 ;;
    restore) restore_backup "$RESTORE_ID"; exit $? ;;
esac

OS_RELEASE="$ROOT/etc/os-release"
if [ ! -r "$OS_RELEASE" ]; then
    error "/etc/os-release not found. This script requires a modern Linux distribution."
    exit 1
fi

get_os_var() {
    sed -n "s/^$1=//p" "$OS_RELEASE" | tail -n 1 | sed "s/^[\"']//; s/[\"']\$//"
}

OS_ID=$(get_os_var ID)
OS_NAME=$(get_os_var PRETTY_NAME)
echo "Distribution: ${OS_NAME:-${OS_ID:-unknown}}"

case "$OS_ID" in
    ubuntu|pop|elementary|neon|zorin)
        ubuntu_main
        ;;
    linuxmint)
        # LMDE, the Debian edition, uses the same ID.
        if [ -n "$(get_os_var UBUNTU_CODENAME)" ]; then
            ubuntu_main
        else
            debian_main
        fi
        ;;
    debian|mx)
        debian_main
        ;;
    arch|endeavouros|garuda|arcolinux)
        arch_main
        ;;
    cachyos)
        cachyos_main
        ;;
    manjaro)
        error "Manjaro has its own repositories. Use: sudo pacman-mirrors --fasttrack"
        exit 1
        ;;
    kali)
        error "Kali has its own repositories. http://http.kali.org/kali already redirects to a nearby mirror."
        exit 1
        ;;
    *)
        error "Unsupported distribution: ${OS_ID:-unknown}. No changes made."
        exit 1
        ;;
esac
