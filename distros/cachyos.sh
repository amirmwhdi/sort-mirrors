#!/bin/bash
# CachyOS, which uses its own repositories and the Arch Linux ones.
#
# Reads: TARGET (cachyos, arch, both or empty to ask), ASSUME_YES

# shellcheck source=distros/arch.sh
source "$DISTRO_DIR/arch.sh"

CACHYOS_OFFICIAL="https://cdn77.cachyos.org/repo/"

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
    printf '%s\n' "$CACHYOS_OFFICIAL" "$list" | clean_urls | grep '^https:'
}

# Prints the database path of every repository in pacman.conf that uses a CachyOS
# mirrorlist, for example x86_64_v3/cachyos-core-v3/cachyos-core-v3.db.
cachyos_databases() {
    awk '
        /^[ \t]*\[.*\][ \t]*$/ {
            repo = $0
            gsub(/[][ \t]/, "", repo)
        }
        /^[ \t]*Include[ \t]*=/ && repo != "" && repo != "options" {
            file = $0
            sub(/^[^=]*=[ \t]*/, "", file)
            sub(/[ \t]*$/, "", file)
            if (file == "/etc/pacman.d/cachyos-mirrorlist") dir = "x86_64"
            else if (file == "/etc/pacman.d/cachyos-v3-mirrorlist") dir = "x86_64_v3"
            else if (file == "/etc/pacman.d/cachyos-v4-mirrorlist") dir = "x86_64_v4"
            else next
            print dir "/" repo "/" repo ".db"
        }
    ' "$ROOT/etc/pacman.conf" 2>/dev/null
}

update_cachyos_mirrors() {
    local level name file path selected mirrors changes=()
    local verify=("x86_64/cachyos/cachyos.db")
    for path in $(cachyos_databases); do
        [ "$path" = "${verify[0]}" ] || verify+=("$path")
    done

    if [ ! -f "$ROOT/etc/pacman.d/cachyos-mirrorlist" ]; then
        error "/etc/pacman.d/cachyos-mirrorlist does not exist."
        return 1
    fi
    log "Fetching the CachyOS mirror list..."
    # cachyos.files (about 6 MB) is the speed test, cachyos.db if a mirror lacks it.
    selected=$(select_mirrors pacman "$CACHYOS_OFFICIAL" "${verify[0]}" \
        "x86_64/cachyos/cachyos.files ${verify[0]}" "$(get_cachyos_mirrors)" "${verify[@]}") || return 1
    mapfile -t mirrors <<< "$selected"

    # Each CPU level has its own directory, pacman.conf defines $arch_v3 and $arch_v4.
    for level in "" _v3 _v4; do
        name="cachyos${level/_/-}-mirrorlist"
        file="$ROOT/etc/pacman.d/$name"
        [ -f "$file" ] || continue
        write_mirrorlist "\$arch$level/\$repo" "${mirrors[@]}" > "$WORK_DIR/$name"
        changes+=("$file" "$WORK_DIR/$name")
    done
    apply_changes "sudo pacman -Syyu" "${changes[@]}"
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

# Prints the chosen target.
choose_target() {
    local labels=("Only CachyOS Mirrors" "Only Arch Linux Mirrors" "Both")
    local values=(cachyos arch both)
    local selected=0 key rest
    draw_menu "$selected" "${labels[@]}"
    while IFS= read -rsn1 key; do
        if [ -z "$key" ]; then
            log ""
            echo "${values[$selected]}"
            return 0
        fi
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
    local target="$TARGET" status=0
    require_commands curl awk sed grep sort xargs od || return 1
    require_x86_64 || return 1

    if [ -z "$target" ]; then
        if [ "$ASSUME_YES" -eq 1 ]; then
            target="both"
        elif [ ! -t 0 ]; then
            error "Use --target cachyos, arch or both when there is no terminal."
            return 1
        else
            target=$(choose_target) || return 1
        fi
    fi

    if [ "$target" != "arch" ]; then
        echo "=== CachyOS mirrors ==="
        update_cachyos_mirrors || status=1
    fi
    if [ "$target" != "cachyos" ]; then
        echo "=== Arch Linux mirrors ==="
        update_arch_mirrors || status=1
    fi
    return "$status"
}
