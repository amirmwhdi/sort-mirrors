#!/bin/bash
# Debian and the derivatives that use the Debian archive.

get_debian_mirrors() {
    local list
    list=$(fetch_url "https://www.debian.org/mirror/list-full" |
        grep -Eo 'Packages over HTTP: <tt><a [^>]*href="[^"]+"' |
        sed 's/.*href="//; s/"$//' | clean_urls)
    if [ -z "$list" ]; then
        warn "The mirror page is not available, using the mirror master list."
        list=$(fetch_url "https://mirror-master.debian.org/status/Mirrors.masterlist" |
            awk '/^Site:/ { site = $2 } /^Archive-http:/ { print "http://" site $2 }' |
            clean_urls)
    fi
    printf '%s\n' "$list"
}

debian_main() {
    local arch all candidates
    local official="http://deb.debian.org/debian/"
    local pattern='^(deb|cdn-fastly[.]deb|httpredir|ftp[0-9]*([.][a-z]+)?)[.]debian[.]org/debian/$'
    require_commands curl awk sed grep sort xargs od dpkg || return 1
    arch=$(dpkg --print-architecture) || return 1

    log "Fetching the Debian mirror list..."
    all=$(get_debian_mirrors)
    [ -n "$all" ] || warn "No mirror list is available, only the official mirror will be tested."
    candidates=$(printf '%s\n' "$official" "$all" | clean_urls)

    # Contents-all.gz is about 40 MB; the main package list is about 10 MB.
    apt_update_mirrors "Debian" "$arch" "$official" "$pattern" "$candidates" "$all" "main/Contents-all.gz"
}
