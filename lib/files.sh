#!/bin/bash
# Changing system files safely: preview, confirmation, backups and atomic writes.
#
# Reads: ROOT (test root), DRY_RUN (1 to only show the changes), ASSUME_YES

BACKUP_ROOT="$ROOT/var/backups/sort-mirrors"

# Path of the backup made by the last create_snapshot call.
_snapshot=""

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

# Copies the files to a new backup directory.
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
    _snapshot="$BACKUP_ROOT/$id"
    for file in "$@"; do
        copy="$_snapshot${file#"$ROOT"}"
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

# Usage: apply_changes NEXT_STEP TARGET NEW_CONTENT_FILE [TARGET NEW_CONTENT_FILE]...
# Shows the difference, asks, makes a backup and replaces all targets or none.
# NEXT_STEP is the command the user should run once the files have changed.
apply_changes() {
    local next_step="$1" targets=() contents=() real i
    shift
    while [ "$#" -ge 2 ]; do
        real=$(readlink -f -- "$1")
        if cmp -s -- "$real" "$2"; then
            log "${1#"$ROOT"} already uses these mirrors."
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
            restore_files "$_snapshot" "${targets[@]}"
            return 1
        fi
    done
    echo "Updated: ${targets[*]#"$ROOT"}"
    echo "Backup:  ${_snapshot#"$ROOT"} (undo with --restore)"
    echo "Run '$next_step' to use the new mirrors."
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
    echo "Restored $id. The replaced files were saved to ${_snapshot#"$ROOT"}."
}
