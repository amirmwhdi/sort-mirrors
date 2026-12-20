# Finds or replaces distribution mirrors in APT source files.
#
# Variables:
#   mode     "scan" prints "TYPE SUITE" for every matching entry,
#            "uris" prints the matching mirror URIs,
#            "rewrite" prints the file with the matching URIs replaced by new
#   format   "list" (one entry per line) or "sources" (DEB822)
#   known    file with the URLs of all known mirrors
#   pattern  regular expression for official mirrors, without the scheme
#   new      the new mirror URL
#
# Only URIs of known mirrors match. Third-party repositories, security repositories
# and disabled entries are left alone, as are comments and all other fields.
# Files with CRLF line endings keep them.

function normalize(url) {
    sub(/^https?:\/\//, "", url)
    gsub(/\/+/, "/", url)
    sub(/\/*$/, "/", url)
    return tolower(url)
}

function is_mirror(url) {
    if (url !~ /^https?:\/\//) return 0
    url = normalize(url)
    return (url in known_urls) || (url ~ pattern)
}

function is_security(suite) {
    return suite ~ /-security$/
}

# The same URL apart from case and trailing slashes is kept as it is written.
function same_url(a, b) {
    a = tolower(a)
    b = tolower(b)
    sub(/\/*$/, "", a)
    sub(/\/*$/, "", b)
    return a == b
}

function replacement(uri) {
    return same_url(uri, new) ? uri : new
}

function do_line(line,    text, cr, prefix, rest, uri, tail, type, words) {
    text = line
    cr = sub(/\r$/, "", text) ? "\r" : ""
    if (text !~ /^[ \t]*deb(-src)?[ \t]/) {
        if (mode == "rewrite") print line
        return
    }
    rest = text
    match(rest, /^[ \t]*deb(-src)?[ \t]+/)
    prefix = substr(rest, 1, RLENGTH)
    rest = substr(rest, RLENGTH + 1)
    type = (prefix ~ /deb-src/) ? "deb-src" : "deb"
    if (match(rest, /^\[[^]]*\][ \t]*/)) {
        prefix = prefix substr(rest, 1, RLENGTH)
        rest = substr(rest, RLENGTH + 1)
    }
    match(rest, /^[^ \t]+/)
    uri = substr(rest, 1, RLENGTH)
    tail = substr(rest, RLENGTH + 1)
    split(tail, words)
    if (!is_mirror(uri) || is_security(words[1])) {
        if (mode == "rewrite") print line
    } else if (mode == "rewrite") {
        print prefix replacement(uri) tail cr
    } else if (mode == "uris") {
        print uri
    } else {
        print type, words[1]
    }
}

function do_stanza(    i, j, k, n, cr, field, value, words, fields, suites, types, ns, nt, matches, regular, disabled, used, out) {
    for (i = 1; i <= count; i++) {
        fields[i] = ""
        if (lines[i] ~ /^#/) continue
        value = lines[i]
        sub(/\r$/, "", value)
        if (value ~ /^[^ \t:]+:/) {
            field = tolower(substr(value, 1, index(value, ":") - 1))
            value = substr(value, index(value, ":") + 1)
        }
        fields[i] = field
        n = split(value, words)
        for (j = 1; j <= n; j++) {
            if (field == "types") types[++nt] = words[j]
            if (field == "suites") {
                suites[++ns] = words[j]
                if (!is_security(words[j])) regular = 1
            }
            if (field == "uris" && is_mirror(words[j])) matches = 1
            # The values that apt reads as false.
            if (field == "enabled" && tolower(words[j]) ~ /^(no|false|without|off|disable|0)$/) disabled = 1
        }
    }
    matches = matches && regular && !disabled

    if (mode == "scan") {
        if (matches)
            for (j = 1; j <= nt; j++)
                for (k = 1; k <= ns; k++)
                    print types[j], suites[k]
    } else if (mode == "uris") {
        if (matches)
            for (i = 1; i <= count; i++)
                if (fields[i] == "uris") {
                    value = lines[i]
                    sub(/\r$/, "", value)
                    sub(/^[^ \t:]+:/, "", value)
                    n = split(value, words)
                    for (j = 1; j <= n; j++)
                        if (is_mirror(words[j])) print words[j]
                }
    } else {
        for (i = 1; i <= count; i++) {
            if (!matches || fields[i] != "uris") {
                print lines[i]
                continue
            }
            value = lines[i]
            cr = sub(/\r$/, "", value) ? "\r" : ""
            out = ""
            if (value ~ /^[^ \t:]+:/) {
                out = substr(value, 1, index(value, ":"))
                value = substr(value, index(value, ":") + 1)
            }
            n = split(value, words)
            for (j = 1; j <= n; j++) {
                if (!is_mirror(words[j])) out = out " " words[j]
                else if (!used) { out = out " " replacement(words[j]); used = 1 }
            }
            if (out != "") print out cr
        }
    }
    count = 0
}

BEGIN {
    while ((getline url < known) > 0) known_urls[normalize(url)] = 1
    count = 0
}

format == "list" { do_line($0); next }

/^[ \t]*\r?$/ {
    do_stanza()
    if (mode == "rewrite") print
    next
}

{ lines[++count] = $0 }

END { do_stanza() }
