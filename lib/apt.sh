#!/bin/bash
# Replacing the distribution mirror in APT source files.
#
# Reads: ROOT, WORK_DIR, LIB_DIR

APT_POCKETS='-(updates|backports|backports-sloppy|security|proposed|proposed-updates)$'

# Usage: apt_sources MODE FILE PATTERN [NEW_URL], see apt-sources.awk.
apt_sources() {
    local mode="$1" file="$2" pattern="$3" new_url="${4:-}" format="list"
    [[ "$file" == *.sources ]] && format="sources"
    awk -v mode="$mode" -v format="$format" -v known="$WORK_DIR/known-mirrors" \
        -v pattern="$pattern" -v new="$new_url" \
        -f "$LIB_DIR/apt-sources.awk" "$file"
}

# Prints the source files with matching entries. Writes "TYPE SUITE" for each entry
# to WORK_DIR/entries and the mirrors they use to WORK_DIR/current-mirrors.
apt_scan() {
    local pattern="$1" file found
    : > "$WORK_DIR/entries"
    : > "$WORK_DIR/current-mirrors"
    for file in "$ROOT/etc/apt/sources.list" \
        "$ROOT"/etc/apt/sources.list.d/*.list \
        "$ROOT"/etc/apt/sources.list.d/*.sources; do
        [ -f "$file" ] || continue
        if [ ! -r "$file" ]; then
            warn "Skipping ${file#"$ROOT"}: it is not readable."
            continue
        fi
        found=$(apt_sources scan "$file" "$pattern") || return 1
        if [ -n "$found" ]; then
            printf '%s\n' "$file"
            printf '%s\n' "$found" >> "$WORK_DIR/entries"
            apt_sources uris "$file" "$pattern" >> "$WORK_DIR/current-mirrors" || return 1
        fi
    done
}

# Usage: apt_update_mirrors NAME ARCH OFFICIAL PATTERN CANDIDATES KNOWN_MIRRORS SPEED_FILE
#   NAME          distribution name for messages
#   ARCH          dpkg architecture
#   OFFICIAL      URL of the official mirror
#   PATTERN       regular expression for official mirror URLs, without the scheme
#   CANDIDATES    newline-separated mirrors to test
#   KNOWN_MIRRORS newline-separated mirrors that may be replaced
#   SPEED_FILE    large file in dists/RELEASE/ for the speed test, "ARCH" is replaced.
#                 main/binary-ARCH/Packages.xz is used if a mirror does not have it.
apt_update_mirrors() {
    local name="$1" arch="$2" official="$3" pattern="$4" candidates="$5" known="$6"
    local speed_file="${7//ARCH/$2}"
    local list files suites suite release current foreign selected best i changes=()
    local verify=()

    printf '%s\n' "$known" > "$WORK_DIR/known-mirrors"
    list=$(apt_scan "$pattern") || return 1
    if [ -z "$list" ]; then
        error "No $name mirror entry was found in /etc/apt. No changes made."
        return 1
    fi
    mapfile -t files <<< "$list"
    current=$(clean_urls < "$WORK_DIR/current-mirrors")
    echo "Files:        ${files[*]#"$ROOT"}"
    echo "Current:      $(tr '\n' ' ' <<< "$current")"

    # The release comes from the entries themselves: /etc/os-release has the wrong
    # codename on derivatives such as Linux Mint, and on Debian unstable. The first
    # entry decides, so that sid wins over experimental listed after it.
    suites=$(awk '{ print $2 }' "$WORK_DIR/entries" | grep -E '^[A-Za-z0-9._-]+$' | awk '!seen[$0]++')
    release=$(grep -Ev -- "$APT_POCKETS" <<< "$suites" | head -n 1)
    [ -n "$release" ] || release=$(sed -E "s/$APT_POCKETS//" <<< "$suites" | head -n 1)
    if [ -z "$release" ]; then
        error "Could not determine the release used in /etc/apt."
        return 1
    fi
    echo "Release:      $release"

    # Every architecture that apt downloads must be on the mirror.
    foreign=$(dpkg --print-foreign-architectures 2>/dev/null | grep -E '^[a-z0-9-]+$')
    echo "Architecture: $(tr '\n' ' ' <<< "$arch $foreign")"
    echo ""
    verify=("dists/$release/main/binary-$arch/Release")
    for suite in $foreign; do
        verify+=("dists/$release/main/binary-$suite/Release")
    done
    for suite in $suites; do
        verify+=("dists/$suite/Release")
    done
    if grep -q '^deb-src ' "$WORK_DIR/entries"; then
        verify+=("dists/$release/main/source/Release")
    fi

    # The mirrors in use are candidates too: cloud and country mirrors such as
    # us-east-1.ec2.archive.ubuntu.com are not in the public lists.
    candidates=$(printf '%s\n' "$current" "$candidates" | clean_urls)
    # Keep HTTPS if it is used now. Mirrors that do not support it fail the test.
    if grep -q '^https:' <<< "$current"; then
        log "HTTPS is in use, so only HTTPS mirrors are tested."
        candidates=$(sed 's#^http:#https:#' <<< "$candidates" | clean_urls)
    else
        candidates=$(prefer_https <<< "$candidates")
    fi

    selected=$(select_mirrors apt "$official" "${verify[0]}" \
        "dists/$release/$speed_file dists/$release/main/binary-$arch/Packages.xz" \
        "$candidates" "${verify[@]}") || return 1
    best=$(head -n 1 <<< "$selected")

    for i in "${!files[@]}"; do
        apt_sources rewrite "${files[$i]}" "$pattern" "$best" > "$WORK_DIR/new.$i" || return 1
        changes+=("${files[$i]}" "$WORK_DIR/new.$i")
    done
    apply_changes "sudo apt update" "${changes[@]}"
}
