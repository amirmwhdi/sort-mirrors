#!/bin/bash
# Finds the fastest package mirrors and applies them to the system.
#
# Layout:
#   lib/      shared code, loaded at start
#   distros/  one file per supported distribution, loaded when it is needed.
#             distros/NAME.sh defines NAME_main, see "Adding a distribution" in README.md
#
# SORT_MIRRORS_ROOT makes the script use another directory as the file system root.
# The tests use it, and it needs no root privileges.

set -uo pipefail
export LC_ALL=C

if [ "${BASH_VERSINFO[0]}" -lt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -lt 4 ]; }; then
    echo "ERROR: Bash 4.4 or newer is required." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"

# Settings read by the modules.
# shellcheck disable=SC2034
{
    LIB_DIR="$SCRIPT_DIR/lib"
    DISTRO_DIR="$SCRIPT_DIR/distros"
    ROOT="${SORT_MIRRORS_ROOT:-}"
    [ -z "$ROOT" ] || ROOT="$(readlink -f -- "$ROOT")"
    # The real root is no test root: sudo is still needed there.
    [ "$ROOT" != "/" ] || ROOT=""
    ASSUME_YES=0
    DRY_RUN=0
    TARGET=""
    LIMIT=0
}
ACTION="update"
RESTORE_ID=""

usage() {
    cat << 'EOF'
Usage: ./sort-mirrors.sh [OPTION]...

Finds the fastest package mirrors for this system and applies them. Every complete
and up-to-date mirror gets a download test of about 2 seconds plus its connection
time, one at a time, and the mirrors are sorted by download speed. With hundreds of
mirrors this takes 15 to 50 minutes; --limit 50 makes it a few minutes.

Options:
  -n, --dry-run         show what would change, without changing anything
  -y, --yes             do not ask for confirmation
  -l, --limit N         speed-test only the N mirrors with the lowest latency
      --target NAME     CachyOS only: cachyos, arch or both
      --list-backups    list the available backups
      --restore [ID]    restore a backup (default: the newest one)
  -h, --help            show this help

Exit status is 0 on success (also if you decline the changes), 1 on failure and 130
when stopped with Ctrl-C.
EOF
}

# Some options are only read by the modules.
# shellcheck disable=SC2034
while [ "$#" -gt 0 ]; do
    case "$1" in
        # --name=value becomes --name value, -l5 becomes -l 5, -ny becomes -n -y.
        --*=*) set -- "${1%%=*}" "${1#*=}" "${@:2}"; continue ;;
        -l?*) set -- -l "${1:2}" "${@:2}"; continue ;;
        -[!-]?*) set -- "${1:0:2}" "-${1:2}" "${@:2}"; continue ;;
        -n|--dry-run) DRY_RUN=1 ;;
        -y|--yes) ASSUME_YES=1 ;;
        -l|--limit)
            LIMIT="${2:-}"
            if [[ ! "$LIMIT" =~ ^[1-9][0-9]*$ ]]; then
                echo "ERROR: --limit needs a number greater than 0." >&2
                exit 1
            fi
            shift
            ;;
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

load_failed() {
    echo "ERROR: Could not load $1" >&2
    exit 1
}
# shellcheck source=lib/ui.sh
source "$LIB_DIR/ui.sh" || load_failed "$LIB_DIR/ui.sh"
# shellcheck source=lib/mirrors.sh
source "$LIB_DIR/mirrors.sh" || load_failed "$LIB_DIR/mirrors.sh"
# shellcheck source=lib/files.sh
source "$LIB_DIR/files.sh" || load_failed "$LIB_DIR/files.sh"
# shellcheck source=lib/apt.sh
source "$LIB_DIR/apt.sh" || load_failed "$LIB_DIR/apt.sh"
# shellcheck source=lib/pacman.sh
source "$LIB_DIR/pacman.sh" || load_failed "$LIB_DIR/pacman.sh"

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

# Prints the module for this system, or explains why there is none.
detect_distro() {
    local id like
    id=$(get_os_var ID)
    like=" $(get_os_var ID_LIKE) "
    case "$id" in
        ubuntu|pop|elementary|neon|zorin) echo ubuntu ;;
        linuxmint)
            # LMDE, the Debian edition, uses the same ID.
            if [ -n "$(get_os_var UBUNTU_CODENAME)" ]; then echo ubuntu; else echo debian; fi
            ;;
        debian|mx) echo debian ;;
        arch|endeavouros|garuda|arcolinux) echo arch ;;
        cachyos) echo cachyos ;;
        manjaro)
            error "Manjaro has its own repositories. Use: sudo pacman-mirrors --fasttrack"
            return 1
            ;;
        kali)
            error "Kali has its own repositories. http://http.kali.org/kali already redirects to a nearby mirror."
            return 1
            ;;
        *)
            # Only APT derivatives are safe to guess: entries that do not point to the
            # Ubuntu or Debian archive are never changed. Arch derivatives such as
            # Manjaro and Artix would get foreign repositories.
            case "$like" in
                *" ubuntu "*) echo ubuntu ;;
                *" debian "*) echo debian ;;
                *)
                    error "Unsupported distribution: ${id:-unknown}. No changes made."
                    return 1
                    ;;
            esac
            ;;
    esac
}

OS_NAME=$(get_os_var PRETTY_NAME)
echo "Distribution: ${OS_NAME:-$(get_os_var ID)}"
DISTRO=$(detect_distro) || exit 1

# shellcheck source=/dev/null
if ! source "$DISTRO_DIR/$DISTRO.sh"; then
    error "Could not load $DISTRO_DIR/$DISTRO.sh"
    exit 1
fi
"${DISTRO}_main"
