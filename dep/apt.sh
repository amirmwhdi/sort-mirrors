#!/bin/bash
# Mirror replacement for APT-based distributions.

APT_FILES=()

apt_sources() {
    local mode="$1" file="$2" new_url="${3:-}" format="list"
    [[ "$file" == *.sources ]] && format="sources"
    awk -v mode="$mode" -v format="$format" -v known="$WORK_DIR/known-mirrors" \
        -v pattern="$APT_PATTERN" -v new="$new_url" \
        -f "$MODULE_DIR/apt-sources.awk" "$file"
}

# Prints "TYPE SUITE" for each matching entry and fills APT_FILES with their files.
apt_scan() {
    local file found
    APT_FILES=()
    : > "$WORK_DIR/entries"
    for file in "$ROOT/etc/apt/sources.list" \
        "$ROOT"/etc/apt/sources.list.d/*.list \
        "$ROOT"/etc/apt/sources.list.d/*.sources; do
        [ -f "$file" ] || continue
        if [ ! -r "$file" ]; then
            warn "Skipping ${file#"$ROOT"}: it is not readable."
            continue
        fi
        found=$(apt_sources scan "$file") || return 1
        if [ -n "$found" ]; then
            APT_FILES+=("$file")
            printf '%s\n' "$found" >> "$WORK_DIR/entries"
        fi
    done
}

# Usage: apt_update_mirrors NAME ARCH CANDIDATES KNOWN_MIRRORS
# The module sets OFFICIAL and APT_PATTERN first.
apt_update_mirrors() {
    local name="$1" arch="$2" candidates="$3" known="$4"
    local suites suite release pocket i changes=()
    pocket='-(updates|backports|backports-sloppy|security|proposed|proposed-updates)$'

    printf '%s\n' "$known" > "$WORK_DIR/known-mirrors"
    apt_scan || return 1
    if [ "${#APT_FILES[@]}" -eq 0 ]; then
        error "No $name mirror entry was found in /etc/apt. No changes made."
        return 1
    fi
    echo "Files:        ${APT_FILES[*]#"$ROOT"}"

    # The release comes from the entries themselves: /etc/os-release has the wrong
    # codename on derivatives such as Linux Mint, and on Debian unstable.
    suites=$(awk '{ print $2 }' "$WORK_DIR/entries" | grep -E '^[A-Za-z0-9._-]+$' | sort -u)
    release=$(grep -Ev -- "$pocket" <<< "$suites" | head -n 1)
    [ -n "$release" ] || release=$(sed -E "s/$pocket//" <<< "$suites" | head -n 1)
    if [ -z "$release" ]; then
        error "Could not determine the release used in /etc/apt."
        return 1
    fi
    echo "Release:      $release"
    echo ""

    LATENCY_PATH="dists/$release/main/binary-$arch/Release"
    SPEED_PATH="dists/$release/main/binary-$arch/Packages.xz"
    VERIFY_KIND="apt"
    VERIFY_PATHS=("$LATENCY_PATH")
    for suite in $suites; do
        VERIFY_PATHS+=("dists/$suite/Release")
    done
    if grep -q '^deb-src ' "$WORK_DIR/entries"; then
        VERIFY_PATHS+=("dists/$release/main/source/Release")
    fi
    case "$release" in
        sid|unstable|testing) ROLLING=1 ;;
        *) ROLLING=0 ;;
    esac

    select_mirrors "$candidates" || return 1

    for i in "${!APT_FILES[@]}"; do
        apt_sources rewrite "${APT_FILES[$i]}" "${SELECTED[0]}" > "$WORK_DIR/new.$i" || return 1
        changes+=("${APT_FILES[$i]}" "$WORK_DIR/new.$i")
    done
    apply_changes "${changes[@]}" || return 1
    [ "$CHANGED" -eq 0 ] || echo "Run 'sudo apt update' to refresh the package lists."
}
