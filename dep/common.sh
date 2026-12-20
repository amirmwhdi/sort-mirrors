#!/bin/bash
# Shared helpers: downloading lists, ranking mirrors, and changing system files safely.
#
# Before calling select_mirrors, a module sets:
#   OFFICIAL      base URL of the official mirror, used as the reference copy
#   LATENCY_PATH  small file requested from every candidate
#   SPEED_PATH    larger file used to measure the download speed of the finalists
#   VERIFY_PATHS  files a mirror must have, in an up-to-date version
#   VERIFY_KIND   "apt" or "pacman", decides how file contents are checked
#   ROLLING       1 if the repository changes daily, otherwise 0

COUNT=5
FINALISTS=10
MAX_BATCHES=5
JOBS=20
DAY=86400

ROOT="${SORT_MIRRORS_ROOT:-}"
[ -z "$ROOT" ] || ROOT="$(readlink -f -- "$ROOT")"
BACKUP_ROOT="$ROOT/var/backups/sort-mirrors"

SELECTED=()
CHECKED_PATHS=()
CHECKED_MTIMES=()
CHANGED=0

log()   { printf '%s\n' "$*" >&2; }
warn()  { printf 'WARN: %s\n' "$*" >&2; }
error() { printf 'ERROR: %s\n' "$*" >&2; }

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

# ---------------------------------------------------------------- mirror lists

fetch_url() {
    curl -fsSL --compressed --connect-timeout 10 --max-time 60 --retry 2 \
        -A "sort-mirrors" "$1"
}

# Keep only plain http(s) URLs, with single slashes and exactly one at the end.
clean_urls() {
    grep -E '^https?://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~%+-]*)*$' |
        sed -E 's#([^:/])/+#\1/#g; s#/*$#/#' |
        awk '!seen[$0]++'
}

# When a mirror is listed with both schemes, test it once, over HTTPS.
prefer_https() {
    awk '{
        key = $0
        sub(/^https?:/, "", key)
        if (!(key in url)) { order[++n] = key; url[key] = $0 }
        else if ($0 ~ /^https:/) url[key] = $0
    } END { for (i = 1; i <= n; i++) print url[order[i]] }'
}

# -------------------------------------------------------------------- ranking

# Prints "SECONDS URL" if the file exists on the mirror, "-" if it does not.
probe_latency() {
    local path="$1" url="$2" out
    if out=$(curl -sL --max-redirs 3 -r 0-1023 --connect-timeout 5 --max-time 10 \
        -o /dev/null -w '%{http_code} %{time_total}' "$url$path"); then
        case "$out" in
            200\ *|206\ *)
                printf '%s %s\n' "${out#* }" "$url"
                return
                ;;
        esac
    fi
    printf '%s\n' "-"
}
export -f probe_latency

show_progress() {
    local total="$1" done_count=0 line
    while IFS= read -r line; do
        done_count=$((done_count + 1))
        [ -t 2 ] && printf '\r  %d/%d tested' "$done_count" "$total" >&2
        printf '%s\n' "$line"
    done
    [ -t 2 ] && printf '\n' >&2
    return 0
}

# Downloads the start of a file into PREFIX.body and PREFIX.head, prints the HTTP code.
probe_file() {
    local url="$1" prefix="$2"
    rm -f -- "$prefix.body" "$prefix.head"
    curl -sL --max-redirs 3 -r 0-1023 --connect-timeout 10 --max-time 20 \
        -D "$prefix.head" -o "$prefix.body" -w '%{http_code}' "$url"
}

# Some servers answer 200 with a welcome page, so look at the contents too.
valid_body() {
    local file="$1" magic
    [ -s "$file" ] || return 1
    if [ "$VERIFY_KIND" = "apt" ]; then
        grep -Eq '^(Origin|Suite|Codename|Architecture):' "$file"
    else
        magic=$(od -An -tx1 -N4 "$file" | tr -d ' \n')
        case "$magic" in
            1f8b*|28b52ffd|fd377a58|425a68*) return 0 ;;
            *) return 1 ;;
        esac
    fi
}

# Prints the Last-Modified time as a Unix timestamp, or 0 if it is unknown.
header_mtime() {
    local value
    value=$(tr -d '\r' < "$1" | sed -n 's/^[Ll]ast-[Mm]odified: *//p' | tail -n 1)
    if [ -n "$value" ]; then
        date -d "$value" +%s 2>/dev/null || echo 0
    else
        echo 0
    fi
}

# Looks up VERIFY_PATHS on the official mirror. Paths it does not have are skipped,
# because no mirror could have them. Fails if the first (mandatory) one is missing.
prepare_reference() {
    local path code prefix="$WORK_DIR/reference" first=1
    CHECKED_PATHS=()
    CHECKED_MTIMES=()
    for path in "${VERIFY_PATHS[@]}"; do
        code=$(probe_file "$OFFICIAL$path" "$prefix")
        case "$code" in
            200|206)
                CHECKED_PATHS+=("$path")
                if valid_body "$prefix.body"; then
                    CHECKED_MTIMES+=("$(header_mtime "$prefix.head")")
                else
                    CHECKED_MTIMES+=(0)
                fi
                ;;
            404|410)
                if [ "$first" -eq 1 ]; then
                    error "$OFFICIAL$path does not exist."
                    error "This release or architecture is not on the official mirror (it may be end-of-life)."
                    return 1
                fi
                warn "The official mirror has no $path, ignoring it."
                ;;
            *)
                warn "Could not reach $OFFICIAL, mirror freshness will not be checked for $path."
                CHECKED_PATHS+=("$path")
                CHECKED_MTIMES+=(0)
                ;;
        esac
        first=0
    done
}

# A mirror is stale if it lacks a change that has been public for over a day. Daily
# repositories always have a recent change, so there the distance itself is limited.
is_stale() {
    local mirror="$1" official="$2" now
    [ "$mirror" -gt 0 ] && [ "$official" -gt 0 ] && [ "$mirror" -lt "$official" ] || return 1
    now=$(date +%s)
    [ $((now - official)) -gt "$DAY" ] && return 0
    [ "$ROLLING" -eq 1 ] && [ $((official - mirror)) -gt $((2 * DAY)) ]
}

# Writes "ok" or the reason for rejecting the mirror to PREFIX.result.
verify_mirror() {
    local url="$1" prefix="$2" i code
    for i in "${!CHECKED_PATHS[@]}"; do
        code=$(probe_file "$url${CHECKED_PATHS[$i]}" "$prefix")
        # The mirror has answered before, so give a failed connection a second chance.
        [ "$code" != "000" ] || code=$(probe_file "$url${CHECKED_PATHS[$i]}" "$prefix")
        case "$code" in
            200|206) ;;
            000) echo "connection failed" > "$prefix.result"; return ;;
            *) echo "no ${CHECKED_PATHS[$i]}" > "$prefix.result"; return ;;
        esac
        if ! valid_body "$prefix.body"; then
            echo "invalid ${CHECKED_PATHS[$i]}" > "$prefix.result"
            return
        fi
        if is_stale "$(header_mtime "$prefix.head")" "${CHECKED_MTIMES[$i]}"; then
            echo "out of date" > "$prefix.result"
            return
        fi
    done
    echo "ok" > "$prefix.result"
}

# Prints bytes per second, 0 on failure. Hitting the time limit is fine.
measure_speed() {
    local out
    out=$(curl -sL --max-redirs 3 -r 0-4194303 --connect-timeout 5 --max-time 6 \
        -o /dev/null -w '%{http_code} %{speed_download}' "$1$SPEED_PATH")
    case "$out" in
        200\ *|206\ *) out="${out#* }"; echo "${out%%.*}" ;;
        *) echo 0 ;;
    esac
}

# Fills SELECTED with the best mirrors from a newline-separated list, fastest first.
select_mirrors() {
    local candidates="$1" total ranked batch line url result offset i speed
    local verified=() results=""
    SELECTED=()

    prepare_reference || return 1

    total=$(wc -l <<< "$candidates")
    log "Testing $total mirrors..."
    ranked=$(tr '\n' '\0' <<< "$candidates" |
        xargs -0 -r -n 1 -P "$JOBS" bash -c 'probe_latency "$@"' _ "$LATENCY_PATH" |
        show_progress "$total" | grep -v '^-$' | sort -n)
    if [ -z "$ranked" ]; then
        error "No mirror has the required files. Check your internet connection."
        return 1
    fi
    log "$(wc -l <<< "$ranked") of $total mirrors answered correctly."

    for ((offset = 0; offset < MAX_BATCHES * FINALISTS; offset += FINALISTS)); do
        mapfile -t batch < <(tail -n "+$((offset + 1))" <<< "$ranked" | head -n "$FINALISTS")
        [ "${#batch[@]}" -gt 0 ] || break
        for i in "${!batch[@]}"; do
            verify_mirror "${batch[$i]#* }" "$WORK_DIR/check.$i" &
        done
        wait
        for i in "${!batch[@]}"; do
            url="${batch[$i]#* }"
            result=$(cat "$WORK_DIR/check.$i.result")
            if [ "$result" = "ok" ]; then
                verified+=("${batch[$i]}")
            else
                log "  Skipping $url ($result)"
            fi
        done
        [ "${#verified[@]}" -ge "$COUNT" ] && break
    done
    if [ "${#verified[@]}" -eq 0 ]; then
        error "No complete and up-to-date mirror was found."
        return 1
    fi

    # One at a time, so that the downloads do not slow each other down.
    log "Measuring download speed of ${#verified[@]} mirrors..."
    for line in "${verified[@]}"; do
        speed=$(measure_speed "${line#* }")
        results+="$speed $line"$'\n'
    done
    results=$(printf '%s' "$results" | sort -s -k1,1nr | head -n "$COUNT")

    echo ""
    echo "=== Fastest mirrors ==="
    awk '{ printf "%2d. %-60s %7.2f MB/s  (latency %.2fs)\n", NR, $3, $1 / 1000000, $2 }' <<< "$results"
    echo ""
    mapfile -t SELECTED < <(awk '{ print $3 }' <<< "$results")
}

# --------------------------------------------------------------- system files

# Replaces DST with the contents of SRC in one step, keeping owner and mode.
replace_file() {
    local src="$1" dst="$2" tmp
    tmp=$(as_root mktemp "$(dirname -- "$dst")/.sort-mirrors.XXXXXX") || return 1
    if as_root cp -- "$src" "$tmp" &&
        as_root chmod --reference="$dst" -- "$tmp" &&
        as_root chown --reference="$dst" -- "$tmp" &&
        as_root cmp -s -- "$src" "$tmp" &&
        as_root mv -f -- "$tmp" "$dst"; then
        return 0
    fi
    as_root rm -f -- "$tmp"
    return 1
}

# Copies files to a new backup directory and stores its path in SNAPSHOT.
create_snapshot() {
    local base id n=0 file copy
    as_root mkdir -p -- "$BACKUP_ROOT" || return 1
    base=$(date +%Y%m%d-%H%M%S)
    id="$base"
    until as_root mkdir -- "$BACKUP_ROOT/$id" 2>/dev/null; do
        n=$((n + 1))
        [ "$n" -le 9 ] || return 1
        id="$base-$n"
    done
    SNAPSHOT="$BACKUP_ROOT/$id"
    for file in "$@"; do
        copy="$SNAPSHOT${file#"$ROOT"}"
        as_root mkdir -p -- "$(dirname -- "$copy")" &&
            as_root cp -p -- "$file" "$copy" &&
            as_root cmp -s -- "$file" "$copy" || return 1
    done
}

restore_files() {
    local snapshot="$1" file status=0
    shift
    for file in "$@"; do
        if ! replace_file "$snapshot${file#"$ROOT"}" "$file"; then
            error "Could not restore $file from $snapshot"
            status=1
        fi
    done
    return "$status"
}

# Usage: apply_changes TARGET NEW_CONTENT_FILE [TARGET NEW_CONTENT_FILE]...
# Shows the difference, asks, makes a backup and replaces all targets or none.
apply_changes() {
    local targets=() contents=() real i
    while [ "$#" -ge 2 ]; do
        real=$(readlink -f -- "$1")
        if cmp -s -- "$real" "$2"; then
            log "$1 already uses these mirrors."
        else
            targets+=("$real")
            contents+=("$2")
        fi
        shift 2
    done
    [ "${#targets[@]}" -gt 0 ] || return 0

    for i in "${!targets[@]}"; do
        echo "--- Changes to ${targets[$i]#"$ROOT"}"
        if command -v diff >/dev/null 2>&1; then
            diff -U 0 "${targets[$i]}" "${contents[$i]}" | grep '^[-+]' | grep -Ev '^(---|\+\+\+) '
        else
            cat -- "${contents[$i]}"
        fi
    done
    echo ""

    if [ "$DRY_RUN" -eq 1 ]; then
        log "Dry run: no changes made."
        return 0
    fi
    if ! confirm "Back up and change these files?"; then
        log "No changes made."
        return 0
    fi
    if ! create_snapshot "${targets[@]}"; then
        error "Backup failed. No changes made."
        return 1
    fi
    for i in "${!targets[@]}"; do
        if ! replace_file "${contents[$i]}" "${targets[$i]}"; then
            error "Could not write ${targets[$i]}. Restoring the previous files."
            restore_files "$SNAPSHOT" "${targets[@]}"
            return 1
        fi
    done
    CHANGED=1
    echo "Updated: ${targets[*]#"$ROOT"}"
    echo "Backup:  ${SNAPSHOT#"$ROOT"} (undo with --restore)"
}

list_backups() {
    local path
    for path in "$BACKUP_ROOT"/[0-9]*; do
        [ -d "$path" ] && printf '%s\n' "${path##*/}"
    done
    return 0
}

# Restores a backup, the newest one by default. The current files are backed up first.
restore_backup() {
    local id="$1" source_dir files=() existing=() file i
    [ -n "$id" ] || id=$(list_backups | tail -n 1)
    if [ -z "$id" ]; then
        error "There are no backups in ${BACKUP_ROOT#"$ROOT"}."
        return 1
    fi
    source_dir="$BACKUP_ROOT/$id"
    if [[ ! "$id" =~ ^[0-9]{8}-[0-9]{6}(-[0-9])?$ ]] || [ ! -d "$source_dir" ]; then
        error "Backup not found: $id (see --list-backups)"
        return 1
    fi
    mapfile -d '' -t files < <(as_root find "$source_dir" -type f -print0)
    for i in "${!files[@]}"; do
        file="$ROOT${files[$i]#"$source_dir"}"
        if [ -f "$file" ]; then
            existing+=("$file")
        else
            warn "Skipping ${file#"$ROOT"}: it no longer exists."
        fi
    done
    if [ "${#existing[@]}" -eq 0 ]; then
        error "Nothing to restore from $id."
        return 1
    fi
    echo "Backup $id contains:"
    printf '  %s\n' "${existing[@]#"$ROOT"}"
    if [ "$DRY_RUN" -eq 1 ]; then
        log "Dry run: no changes made."
        return 0
    fi
    if ! confirm "Restore these files?"; then
        log "No changes made."
        return 0
    fi
    if ! create_snapshot "${existing[@]}"; then
        error "Could not back up the current files. No changes made."
        return 1
    fi
    restore_files "$source_dir" "${existing[@]}" || return 1
    echo "Restored $id. The replaced files were saved to ${SNAPSHOT#"$ROOT"}."
}
