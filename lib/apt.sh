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

# Prints the source files with matching entries, and writes "TYPE SUITE" for
# each entry to WORK_DIR/entries.
apt_scan() {
    local pattern="$1" file found
    : > "$WORK_DIR/entries"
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
        fi
    done
}

# Usage: apt_update_mirrors NAME ARCH OFFICIAL PATTERN CANDIDATES KNOWN_MIRRORS
#   NAME          distribution name for messages
#   ARCH          dpkg architecture
#   OFFICIAL      URL of the official mirror
#   PATTERN       regular expression for official mirror URLs, without the scheme
#   CANDIDATES    newline-separated mirrors to test
#   KNOWN_MIRRORS newline-separated mirrors that may be replaced
apt_update_mirrors() {
    local name="$1" arch="$2" official="$3" pattern="$4" candidates="$5" known="$6"
    local list files suites suite release kind selected best i changes=()
    local verify=()

    printf '%s\n' "$known" > "$WORK_DIR/known-mirrors"
    list=$(apt_scan "$pattern") || return 1
    if [ -z "$list" ]; then
        error "No $name mirror entry was found in /etc/apt. No changes made."
        return 1
    fi
    mapfile -t files <<< "$list"
    echo "Files:        ${files[*]#"$ROOT"}"

    # The release comes from the entries themselves: /etc/os-release has the wrong
    # codename on derivatives such as Linux Mint, and on Debian unstable.
    suites=$(awk '{ print $2 }' "$WORK_DIR/entries" | grep -E '^[A-Za-z0-9._-]+$' | sort -u)
    release=$(grep -Ev -- "$APT_POCKETS" <<< "$suites" | head -n 1)
    [ -n "$release" ] || release=$(sed -E "s/$APT_POCKETS//" <<< "$suites" | head -n 1)
    if [ -z "$release" ]; then
        error "Could not determine the release used in /etc/apt."
        return 1
    fi
    echo "Release:      $release"
    echo ""

    verify=("dists/$release/main/binary-$arch/Release")
    for suite in $suites; do
        verify+=("dists/$suite/Release")
    done
    if grep -q '^deb-src ' "$WORK_DIR/entries"; then
        verify+=("dists/$release/main/source/Release")
    fi
    case "$release" in
        sid|unstable|testing) kind="apt-rolling" ;;
        *) kind="apt" ;;
    esac

    selected=$(select_mirrors "$kind" "$official" "${verify[0]}" \
        "dists/$release/main/binary-$arch/Packages.xz" "$candidates" "${verify[@]}") || return 1
    best=$(head -n 1 <<< "$selected")

    for i in "${!files[@]}"; do
        apt_sources rewrite "${files[$i]}" "$pattern" "$best" > "$WORK_DIR/new.$i" || return 1
        changes+=("${files[$i]}" "$WORK_DIR/new.$i")
    done
    apply_changes "sudo apt update" "${changes[@]}"
}
