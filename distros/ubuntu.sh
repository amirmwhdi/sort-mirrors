#!/bin/bash
# Ubuntu and the derivatives that use the Ubuntu archive.

# Reads the Launchpad mirror page. With "up-to-date", prints only the mirrors that
# Launchpad marks as such; with "all", prints every mirror.
parse_launchpad() {
    awk -v only="$1" '
        function flush_row() {
            if (only == "all" || fresh) printf "%s", urls
            urls = ""
            fresh = 0
        }
        /<tr/ { flush_row() }
        /distromirrorstatusUP"/ { fresh = 1 }
        match($0, /href="https?:\/\/[^"]+">https?</) {
            url = substr($0, RSTART + 6, RLENGTH - 6)
            sub(/".*/, "", url)
            urls = urls url "\n"
        }
        END { flush_row() }
    '
}

ubuntu_main() {
    local arch official pattern page all candidates archive="ports"
    require_commands curl awk sed grep sort xargs od dpkg || return 1
    arch=$(dpkg --print-architecture) || return 1

    # Ubuntu serves the other architectures from a separate archive.
    case "$arch" in
        amd64|i386)
            archive="main"
            official="http://archive.ubuntu.com/ubuntu/"
            pattern='^([a-z0-9-]+[.])*archive[.]ubuntu[.]com/ubuntu/$'
            ;;
        *)
            official="http://ports.ubuntu.com/ubuntu-ports/"
            pattern='^ports[.]ubuntu[.]com/(ubuntu-ports/)?$'
            ;;
    esac

    log "Fetching the Ubuntu mirror list..."
    page=$(fetch_url "https://launchpad.net/ubuntu/+archivemirrors") || page=""
    all=$(parse_launchpad all <<< "$page" | clean_urls)
    candidates=$(parse_launchpad up-to-date <<< "$page" | clean_urls)
    if [ -z "$candidates" ] && [ "$archive" = "main" ]; then
        warn "Launchpad is not available, using mirrors.ubuntu.com."
        candidates=$(fetch_url "http://mirrors.ubuntu.com/mirrors.txt" | clean_urls)
    fi
    if [ "$archive" = "ports" ]; then
        all=$(grep 'ports' <<< "$all")
        candidates=$(grep 'ports' <<< "$candidates")
    else
        all=$(grep -v 'ports' <<< "$all")
        candidates=$(grep -v 'ports' <<< "$candidates")
    fi
    [ -n "$candidates" ] || warn "No mirror list is available, only the official mirror will be tested."
    candidates=$(printf '%s\n' "$official" "$candidates" | clean_urls)

    # Contents-ARCH.gz is about 50 MB; the main package list is only about 1.4 MB.
    apt_update_mirrors "Ubuntu" "$arch" "$official" "$pattern" "$candidates" "$all" "Contents-ARCH.gz"
}
