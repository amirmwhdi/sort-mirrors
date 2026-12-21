#!/bin/bash
# Arch Linux and the derivatives that use the Arch repositories.

ARCH_OFFICIAL="https://geo.mirror.pkgbuild.com/"

# Package databases are not signed, so only HTTPS mirrors are used.
get_arch_mirrors() {
    local url list=""
    for url in \
        "https://archlinux.org/mirrorlist/?country=all&protocol=https&use_mirror_status=on" \
        "https://archlinux.org/mirrorlist/all/https/"; do
        # shellcheck disable=SC2016 # $repo and $arch are literal in mirror lists
        list=$(fetch_url "$url" |
            sed -n 's|^#\{0,1\} *Server = \(https://.*\)\$repo/os/\$arch *$|\1|p' | clean_urls)
        [ -n "$list" ] && break
        warn "No mirrors were found at $url"
    done
    printf '%s\n' "$ARCH_OFFICIAL" "$list" | clean_urls
}

# Also used by the CachyOS module, which uses the Arch repositories as well.
update_arch_mirrors() {
    local file="$ROOT/etc/pacman.d/mirrorlist" selected mirrors
    if [ ! -f "$file" ]; then
        error "/etc/pacman.d/mirrorlist does not exist."
        return 1
    fi
    log "Fetching the Arch Linux mirror list..."
    # extra.files (about 50 MB) is the speed test, extra.db (9 MB) if a mirror lacks it.
    selected=$(select_mirrors pacman "$ARCH_OFFICIAL" "core/os/x86_64/core.db" \
        "extra/os/x86_64/extra.files extra/os/x86_64/extra.db" "$(get_arch_mirrors)" \
        "core/os/x86_64/core.db" "extra/os/x86_64/extra.db") || return 1
    mapfile -t mirrors <<< "$selected"
    # shellcheck disable=SC2016 # expanded by pacman
    write_mirrorlist '$repo/os/$arch' "${mirrors[@]}" > "$WORK_DIR/arch-mirrorlist"
    apply_changes "sudo pacman -Syyu" "$file" "$WORK_DIR/arch-mirrorlist"
}

arch_main() {
    require_commands curl awk sed grep sort xargs od || return 1
    require_x86_64 || return 1
    update_arch_mirrors
}
