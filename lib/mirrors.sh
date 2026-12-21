#!/bin/bash
# Downloading mirror lists and choosing the fastest mirrors.
#
# Reads: WORK_DIR (temporary directory), LIMIT (speed-test only the LIMIT mirrors
# with the lowest latency, 0 for all)

MIRRORS_COUNT=5
MIRRORS_JOBS=20
MIRRORS_DAY=86400
# Seconds of downloading per mirror, on top of the time it needs to connect.
MIRRORS_SPEED_SECONDS=2
# A complete download smaller than this is a page, not the speed-test file.
MIRRORS_MIN_BYTES=262144
# How many of the fastest mirrors are tested a second time.
MIRRORS_RETEST=10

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

# Passes lines through and counts them on the terminal.
show_progress() {
    local total="$1" done_count=0 line
    while IFS= read -r line; do
        done_count=$((done_count + 1))
        [ -t 2 ] && printf '\r  %d/%d tested\033[K' "$done_count" "$total" >&2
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

# Usage: measure_speed URL LATENCY
# Downloads for about MIRRORS_SPEED_SECONDS and prints "STATUS BYTES_PER_SECOND":
#   ok       the speed was measured
#   missing  the mirror does not have the file: 404, an HTML page, or a complete
#            download too small to be the test file (such pages arrive with the
#            headers and would show an absurd speed)
#   failed   anything else, with a speed of 0
# The time before the first byte (connecting, TLS, the request) is left out, so the
# result is the download speed and not the latency.
measure_speed() {
    local url="$1" latency="$2" limit out status
    # Mirrors far away need longer for the first byte.
    limit=$(awk -v l="$latency" -v s="$MIRRORS_SPEED_SECONDS" 'BEGIN { t = s + 1.5 * l; printf "%.1f", (t > 15 ? 15 : t) }')
    out=$(curl -sL --max-redirs 3 -r 0-67108863 --connect-timeout 5 --max-time "$limit" -o /dev/null \
        -w '%{http_code} %{size_download} %{time_total} %{time_starttransfer} %{content_type}' "$url")
    status=$?
    awk -v status="$status" -v min="$MIRRORS_MIN_BYTES" '{
        code = $1; size = $2; duration = $3 - $4; type = tolower($5)
        if (code == 404 || code == 410 || type ~ /^text\/html/) print "missing 0"
        else if (code != 200 && code != 206) print "failed 0"
        else if (status == 0 && size < min) print "missing 0"
        else if (size > 0 && duration > 0) printf "ok %d\n", size / duration
        else print "failed 0"
    }' <<< "${out:-000 0 0 0}"
}

# Usage: mirror_speed MIRROR LATENCY SPEED_PATH...
# Prints "FILE_NUMBER BYTES_PER_SECOND" for the first speed-test file that the mirror
# has, or "0 0" if the test failed.
mirror_speed() {
    local mirror="$1" latency="$2" path out number=0
    shift 2
    for path in "$@"; do
        number=$((number + 1))
        out=$(measure_speed "$mirror$path" "$latency")
        case "$out" in
            missing\ *) continue ;;
            ok\ *) echo "$number ${out#ok }"; return ;;
            *) break ;;
        esac
    done
    echo "0 0"
}

# Usage: report_progress DONE TOTAL START_SECONDS
report_progress() {
    local done_count="$1" total="$2" start="$3" eta
    if [ -t 2 ]; then
        if [ "$done_count" -gt 0 ]; then
            eta=$(( (SECONDS - start) * (total - done_count) / done_count ))
        else
            eta=$((total * (MIRRORS_SPEED_SECONDS + 2)))
        fi
        printf '\r  %d/%d tested, about %d:%02d left\033[K' "$done_count" "$total" $((eta / 60)) $((eta % 60)) >&2
    elif [ "$done_count" -gt 0 ] && [ $((done_count % 25)) -eq 0 ]; then
        log "  $done_count/$total tested"
    fi
}

# ------------------------------------------------------------------ selection

# Checks the ranked mirrors ("LATENCY URL" lines) in parallel and prints the
# complete and up-to-date ones in the same order.
verify_all() {
    local kind="$1" ranked="$2" lines i result running=0
    # Background jobs ignore Ctrl-C, so they are stopped here.
    trap 'jobs -p | xargs -r kill 2>/dev/null; exit 130' INT TERM
    mapfile -t lines <<< "$ranked"
    for i in "${!lines[@]}"; do
        verify_mirror "$kind" "${lines[$i]#* }" "$WORK_DIR/check.$i" &
        running=$((running + 1))
        if [ "$running" -ge "$MIRRORS_JOBS" ]; then
            wait -n
            running=$((running - 1))
        fi
    done
    wait
    trap 'exit 130' INT TERM
    for i in "${!lines[@]}"; do
        result=$(cat "$WORK_DIR/check.$i.result" 2>/dev/null || echo "not checked")
        if [ "$result" = "ok" ]; then
            printf '%s\n' "${lines[$i]}"
        else
            log "  Skipping ${lines[$i]#* } ($result)"
        fi
    done
}

# Usage: select_mirrors KIND OFFICIAL LATENCY_PATH SPEED_PATHS CANDIDATES VERIFY_PATH...
#   KIND          apt or pacman, decides how file contents are checked
#   OFFICIAL      base URL of the official mirror, the reference for freshness
#   LATENCY_PATH  small file requested from every candidate
#   SPEED_PATHS   space-separated large files for the speed test, the first one that
#                 a mirror has is used
#   CANDIDATES    newline-separated base URLs
#   VERIFY_PATH   files a mirror must have in an up-to-date version, the first is mandatory
# Every complete and up-to-date mirror gets a download test, one at a time, and the
# mirrors are sorted by download speed. A smaller fallback file can only make a mirror
# look slower, never faster (pages and tiny files are not counted), so all results are
# compared directly. The best ones are tested a second time and ranked by the average.
# Prints a table on stderr and the fastest mirrors on stdout, fastest first.
select_mirrors() {
    local kind="$1" official="$2" latency_path="$3" speed_paths="$4" candidates="$5"
    local total ranked verified count line url result start n=0 results="" retested=""
    local second top rest
    local paths=()
    mapfile -t paths < <(tr ' ' '\n' <<< "$speed_paths" | awk 'NF && !seen[$0]++')
    shift 5

    prepare_reference "$kind" "$official" "$@" || return 1

    total=$(wc -l <<< "$candidates")
    log "Checking $total mirrors..."
    ranked=$(tr '\n' '\0' <<< "$candidates" |
        xargs -0 -r -n 1 -P "$MIRRORS_JOBS" bash -c 'probe_latency "$@"' _ "$kind" "$WORK_DIR" "$latency_path" |
        show_progress "$total" | grep -v '^-$' | sort -n)
    if [ -z "$ranked" ]; then
        error "No mirror has the required files. Check your internet connection."
        return 1
    fi
    log "$(wc -l <<< "$ranked") of $total mirrors answered correctly."

    verified=$(verify_all "$kind" "$ranked")
    if [ -z "$verified" ]; then
        error "No complete and up-to-date mirror was found."
        return 1
    fi
    count=$(wc -l <<< "$verified")
    log "$count mirrors are complete and up to date."
    if [ "$LIMIT" -gt 0 ] && [ "$count" -gt "$LIMIT" ]; then
        verified=$(head -n "$LIMIT" <<< "$verified")
        count="$LIMIT"
        log "Only the $LIMIT with the lowest latency are speed-tested (--limit)."
    fi

    # One at a time, so that the downloads do not slow each other down.
    log "Testing the download speed of $count mirrors, one at a time..."
    start=$SECONDS
    while IFS= read -r line; do
        report_progress "$n" "$count" "$start"
        n=$((n + 1))
        url="${line#* }"
        result=$(mirror_speed "$url" "${line%% *}" "${paths[@]}")
        if [ "${result%% *}" = "0" ]; then
            [ -t 2 ] && printf '\r\033[K' >&2
            log "  Skipping $url (the speed test failed)"
        else
            # FILE_NUMBER SPEED LATENCY URL
            results+="$result $line"$'\n'
        fi
    done <<< "$verified"
    [ -t 2 ] && printf '\r\033[K' >&2
    if [ -z "$results" ]; then
        error "No mirror could be downloaded from during the speed test."
        return 1
    fi

    # A single sample is noisy, so the best ones are measured again.
    results=$(printf '%s' "$results" | sort -s -k2,2nr)
    top=$(head -n "$MIRRORS_RETEST" <<< "$results")
    rest=$(tail -n "+$((MIRRORS_RETEST + 1))" <<< "$results")
    log "Testing the $(wc -l <<< "$top") fastest mirrors again..."
    while IFS= read -r line; do
        url="${line##* }"
        second=$(mirror_speed "$url" "$(awk '{ print $3 }' <<< "$line")" "${paths[@]}")
        # The average of both runs; a failed second run counts as 0.
        retested+=$(awk -v s="$second" '{ split(s, b, " "); speed = (b[1] == $1 ? b[2] : 0); printf "%s %d %s %s\n", $1, ($2 + speed) / 2, $3, $4 }' <<< "$line")$'\n'
    done <<< "$top"
    log "Speed test finished in $((SECONDS - start)) seconds."

    results=$(printf '%s%s\n' "$retested" "$rest" | awk 'NF' | sort -s -k2,2nr | head -n "$MIRRORS_COUNT")
    {
        echo ""
        echo "=== Fastest mirrors by download speed ==="
        awk '{
            note = ($1 > 1 ? "  (tested with a smaller file)" : "")
            printf "%2d. %-60s %7.2f MB/s  (latency %.2fs)%s\n", NR, $4, $2 / 1000000, $3, note
        }' <<< "$results"
        echo ""
    } >&2
    awk '{ print $4 }' <<< "$results"
}
