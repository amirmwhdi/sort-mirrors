#!/bin/bash
# CachyOS. Needs arch.sh for the Arch Linux repositories it also uses.

get_cachyos_mirrors() {
    local list
    list=$(fetch_url "https://packages.cachyos.org/mirrors" |
        grep -aEo 'https?://[^"'\''<> ]+/repo/?' | clean_urls)
    if [ -z "$list" ]; then
        warn "The mirror page is not available, using the packaged mirror list."
        # shellcheck disable=SC2016 # $arch and $repo are literal in mirror lists
        list=$(fetch_url "https://raw.githubusercontent.com/CachyOS/CachyOS-PKGBUILDS/master/cachyos-mirrorlist/cachyos-mirrorlist" |
            sed -n 's|^Server = \(.*\)\$arch/\$repo *$|\1|p' | clean_urls)
    fi
    printf '%s\n' "$OFFICIAL" "$list" | clean_urls | grep '^https:'
}

# True if pacman.conf includes the given mirrorlist.
mirrorlist_in_use() {
    grep -Eq "^[[:space:]]*Include[[:space:]]*=[[:space:]]*/etc/pacman.d/$1[[:space:]]*$" \
        "$ROOT/etc/pacman.conf" 2>/dev/null
}

update_cachyos_mirrors() {
    local level name file changes=()
    OFFICIAL="https://cdn77.cachyos.org/repo/"
    LATENCY_PATH="x86_64/cachyos/cachyos.db"
    SPEED_PATH="$LATENCY_PATH"
    VERIFY_KIND="pacman"
    VERIFY_PATHS=("$LATENCY_PATH")
    ROLLING=1
    for level in v3 v4; do
        if mirrorlist_in_use "cachyos-$level-mirrorlist"; then
            VERIFY_PATHS+=("x86_64_$level/cachyos-$level/cachyos-$level.db")
        fi
    done

    if [ ! -f "$ROOT/etc/pacman.d/cachyos-mirrorlist" ]; then
        error "/etc/pacman.d/cachyos-mirrorlist does not exist."
        return 1
    fi
    log "Fetching the CachyOS mirror list..."
    select_mirrors "$(get_cachyos_mirrors)" || return 1

    # Each CPU level has its own directory, pacman.conf defines $arch_v3 and $arch_v4.
    for level in "" _v3 _v4; do
        name="cachyos${level/_/-}-mirrorlist"
        file="$ROOT/etc/pacman.d/$name"
        [ -f "$file" ] || continue
        write_mirrorlist "\$arch$level/\$repo" > "$WORK_DIR/$name"
        changes+=("$file" "$WORK_DIR/$name")
    done
    apply_changes "${changes[@]}"
}

draw_menu() {
    local selected="$1" i
    shift
    printf 'Select the mirrors you want to test and apply:\033[K\n' >&2
    for ((i = 1; i <= $#; i++)); do
        if [ "$((i - 1))" -eq "$selected" ]; then
            printf ' -> \033[7m %s \033[0m\033[K\n' "${!i}" >&2
        else
            printf '     %s\033[K\n' "${!i}" >&2
        fi
    done
    printf '(Use Up/Down arrows and Enter to select)\033[K\n' >&2
}

# Sets TARGET to the chosen entry.
choose_target() {
    local labels=("Only CachyOS Mirrors" "Only Arch Linux Mirrors" "Both")
    local values=(cachyos arch both)
    local selected=0 key rest
    draw_menu "$selected" "${labels[@]}"
    while IFS= read -rsn1 key; do
        [ -n "$key" ] || { TARGET="${values[$selected]}"; log ""; return 0; }
        if [ "$key" = $'\e' ]; then
            rest=""
            read -rsn2 -t 1 rest
            case "$rest" in
                '[A'|'OA') selected=$(((selected + 2) % 3)) ;;
                '[B'|'OB') selected=$(((selected + 1) % 3)) ;;
            esac
        fi
        printf '\033[5A' >&2
        draw_menu "$selected" "${labels[@]}"
    done
    return 1
}

cachyos_main() {
    local status=0
    require_commands curl awk sed grep sort xargs od || return 1
    require_x86_64 || return 1

    if [ -z "$TARGET" ]; then
        if [ "$ASSUME_YES" -eq 1 ]; then
            TARGET="both"
        elif [ ! -t 0 ]; then
            error "Use --target cachyos, arch or both when there is no terminal."
            return 1
        else
            choose_target || return 1
        fi
    fi

    if [ "$TARGET" != "arch" ]; then
        echo "=== CachyOS mirrors ==="
        update_cachyos_mirrors || status=1
    fi
    if [ "$TARGET" != "cachyos" ]; then
        echo "=== Arch Linux mirrors ==="
        update_arch_mirrors || status=1
    fi
    [ "$CHANGED" -eq 0 ] || echo "Run 'sudo pacman -Syyu' to refresh the databases."
    return "$status"
}
