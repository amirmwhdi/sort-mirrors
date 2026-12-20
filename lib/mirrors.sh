#!/bin/bash
# Downloading mirror lists and choosing the best mirrors.
#
# Reads: WORK_DIR (temporary directory)

MIRRORS_COUNT=5
MIRRORS_FINALISTS=10
MIRRORS_MAX_BATCHES=5
MIRRORS_JOBS=20
MIRRORS_DAY=86400

# ---------------------------------------------------------------- mirror lists

fetch_url() {
    curl -fsSL --compressed --connect-timeout 10 --max-time 60 --retry 2 \
        -A "sort-mirrors" "$1"
}

# Keeps only plain http(s) URLs, with single slashes and exactly one at the end.
clean_urls() {
    grep -E '^https?://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~%+-]*)*$' |
        sed -E 's#([^:/])/+#\1/#g; s#/*$#/#' |
        awk '!seen[$0]++'
}

# When a mirror is listed with both schemes, tests it once, over HTTPS.
prefer_https() {
    awk '{
        key = $0
        sub(/^https?:/, "", key)
        if (!(key in url)) { order[++n] = key; url[key] = $0 }
        else if ($0 ~ /^https:/) url[key] = $0
    } END { for (i = 1; i <= n; i++) print url[order[i]] }'
}

# --------------------------------------------------------------------- probes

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

# Some servers answer 200 with a welcome, login or block page, so the contents are
# checked too.
valid_body() {
    local kind="$1" file="$2" magic
    [ -s "$file" ] || return 1
    case "$kind" in
        apt)
            grep -Eq '^(Origin|Suite|Codename|Architecture):' "$file"
            ;;
        pacman)
            magic=$(od -An -tx1 -N4 "$file" | tr -d ' \n')
            case "$magic" in
                1f8b*|28b52ffd|fd377a58|425a68*) return 0 ;;
                *) return 1 ;;
            esac
            ;;
    esac
}

# Usage: probe_latency KIND TEMP_DIR PATH URL
# Prints "SECONDS URL" if the mirror has a valid copy of the file, "-" if not.
# Runs in child processes started by xargs.
probe_latency() {
    local kind="$1" dir="$2" path="$3" url="$4" body out
    body=$(mktemp "$dir/probe.XXXXXX") || { printf '%s\n' "-"; return; }
    if out=$(curl -sL --max-redirs 3 -r 0-1023 --connect-timeout 5 --max-time 10 \
        -o "$body" -w '%{http_code} %{time_total}' "$url$path"); then
        case "$out" in
            200\ *|206\ *)
                if valid_body "$kind" "$body"; then
                    rm -f -- "$body"
                    printf '%s %s\n' "${out#* }" "$url"
                    return
                fi
                ;;
        esac
    fi
    rm -f -- "$body"
    printf '%s\n' "-"
}
export -f probe_latency valid_body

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

# A mirror is stale if it lacks a change that has been public for over a day, or
# if it is more than two days behind. The second rule matters for files that change
# every day, such as Debian's -updates, which never have a day-old change.
is_stale() {
    local mirror="$1" official="$2" now
    [ "$mirror" -gt 0 ] && [ "$official" -gt 0 ] && [ "$mirror" -lt "$official" ] || return 1
    now=$(date +%s)
    [ $((now - official)) -gt "$MIRRORS_DAY" ] || [ $((official - mirror)) -gt $((2 * MIRRORS_DAY)) ]
}

# True if an APT Release file has a Valid-Until date in the past: apt refuses it.
is_expired() {
    local value until
    value=$(tr -d '\r' < "$1" | sed -n 's/^Valid-Until: *//p' | head -n 1)
    [ -n "$value" ] || return 1
    until=$(date -d "$value" +%s 2>/dev/null) || return 1
    [ "$until" -lt "$(date +%s)" ]
}

# --------------------------------------------------------------------- checks

# Paths that every mirror must have, and their age on the official mirror.
_checked_paths=()
_checked_mtimes=()

# Looks the paths up on the official mirror. Paths it does not have are skipped,
# because no mirror could have them. Fails if the first (mandatory) one is missing.
prepare_reference() {
    local kind="$1" official="$2" path code prefix="$WORK_DIR/reference" first=1
    shift 2
    _checked_paths=()
    _checked_mtimes=()
    for path in "$@"; do
        code=$(probe_file "$official$path" "$prefix")
        case "$code" in
            200|206)
                _checked_paths+=("$path")
                if valid_body "$kind" "$prefix.body"; then
                    _checked_mtimes+=("$(header_mtime "$prefix.head")")
                else
                    _checked_mtimes+=(0)
                fi
                ;;
            404|410)
                if [ "$first" -eq 1 ]; then
                    error "$official$path does not exist."
                    error "This release or architecture is not on the official mirror (it may be end-of-life)."
                    return 1
                fi
                warn "The official mirror has no $path, ignoring it."
                ;;
            *)
                warn "Could not reach $official, mirror freshness will not be checked for $path."
                _checked_paths+=("$path")
                _checked_mtimes+=(0)
                ;;
        esac
        first=0
    done
}

# Writes "ok" or the reason for rejecting the mirror to PREFIX.result.
verify_mirror() {
    local kind="$1" url="$2" prefix="$3" i code
    for i in "${!_checked_paths[@]}"; do
        code=$(probe_file "$url${_checked_paths[$i]}" "$prefix")
        # The mirror has answered before, so a failed connection gets a second chance.
        [ "$code" != "000" ] || code=$(probe_file "$url${_checked_paths[$i]}" "$prefix")
        case "$code" in
            200|206) ;;
            000) echo "connection failed" > "$prefix.result"; return ;;
            *) echo "no ${_checked_paths[$i]}" > "$prefix.result"; return ;;
        esac
        if ! valid_body "$kind" "$prefix.body"; then
            echo "invalid ${_checked_paths[$i]}" > "$prefix.result"
            return
        fi
        if is_stale "$(header_mtime "$prefix.head")" "${_checked_mtimes[$i]}"; then
            echo "out of date" > "$prefix.result"
            return
        fi
        if [ "$kind" = "apt" ] && is_expired "$prefix.body"; then
            echo "expired ${_checked_paths[$i]}" > "$prefix.result"
            return
        fi
    done
    echo "ok" > "$prefix.result"
}

# Prints bytes per second, 0 on failure. Reaching the time limit is fine.
measure_speed() {
    local out
    out=$(curl -sL --max-redirs 3 -r 0-4194303 --connect-timeout 5 --max-time 6 \
        -o /dev/null -w '%{http_code} %{speed_download}' "$1")
    case "$out" in
        200\ *|206\ *) out="${out#* }"; echo "${out%%.*}" ;;
        *) echo 0 ;;
    esac
}

# ------------------------------------------------------------------ selection

# Usage: select_mirrors KIND OFFICIAL LATENCY_PATH SPEED_PATH CANDIDATES VERIFY_PATH...
#   KIND          apt or pacman, decides how file contents are checked
#   OFFICIAL      base URL of the official mirror, the reference for freshness
#   LATENCY_PATH  small file requested from every candidate
#   SPEED_PATH    larger file used to compare the download speed of the finalists
#   CANDIDATES    newline-separated base URLs
#   VERIFY_PATH   files a mirror must have in an up-to-date version, the first is mandatory
# Prints a table on stderr and the best mirrors on stdout, fastest first.
select_mirrors() {
    local kind="$1" official="$2" latency_path="$3" speed_path="$4" candidates="$5"
    local total ranked batch line url result offset i speed verified=() results=""
    shift 5

    prepare_reference "$kind" "$official" "$@" || return 1

    total=$(wc -l <<< "$candidates")
    log "Testing $total mirrors..."
    ranked=$(tr '\n' '\0' <<< "$candidates" |
        xargs -0 -r -n 1 -P "$MIRRORS_JOBS" bash -c 'probe_latency "$@"' _ "$kind" "$WORK_DIR" "$latency_path" |
        show_progress "$total" | grep -v '^-$' | sort -n)
    if [ -z "$ranked" ]; then
        error "No mirror has the required files. Check your internet connection."
        return 1
    fi
    log "$(wc -l <<< "$ranked") of $total mirrors answered correctly."

    for ((offset = 0; offset < MIRRORS_MAX_BATCHES * MIRRORS_FINALISTS; offset += MIRRORS_FINALISTS)); do
        mapfile -t batch < <(tail -n "+$((offset + 1))" <<< "$ranked" | head -n "$MIRRORS_FINALISTS")
        [ "${#batch[@]}" -gt 0 ] || break
        for i in "${!batch[@]}"; do
            verify_mirror "$kind" "${batch[$i]#* }" "$WORK_DIR/check.$i" &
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
        [ "${#verified[@]}" -ge "$MIRRORS_COUNT" ] && break
    done
    if [ "${#verified[@]}" -eq 0 ]; then
        error "No complete and up-to-date mirror was found."
        return 1
    fi

    # One at a time, so that the downloads do not slow each other down.
    log "Measuring download speed of ${#verified[@]} mirrors..."
    for line in "${verified[@]}"; do
        speed=$(measure_speed "${line#* }$speed_path")
        results+="$speed $line"$'\n'
    done
    results=$(printf '%s' "$results" | sort -s -k1,1nr | head -n "$MIRRORS_COUNT")

    {
        echo ""
        echo "=== Fastest mirrors ==="
        awk '{ printf "%2d. %-60s %7.2f MB/s  (latency %.2fs)\n", NR, $3, $1 / 1000000, $2 }' <<< "$results"
        echo ""
    } >&2
    awk '{ print $3 }' <<< "$results"
}
