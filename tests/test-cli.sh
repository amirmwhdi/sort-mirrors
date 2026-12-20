#!/bin/bash
# Options and distribution detection. Sourced by tests/run.sh.
# shellcheck disable=SC2016 # $repo and $arch are literal in mirror lists

begin "options"
run --help
check "help succeeds" ok
check "help lists the options" says "--dry-run"
run --bogus
check "unknown options fail" fails
run --target x86
check "invalid targets fail" fails
run --restore
check "restore without backups fails" fails
check "restore explains why" says "There are no backups"
run --list-backups
check "listing no backups succeeds" ok

begin "missing os-release"
run --yes
check "fails" fails
check "explains why" says "/etc/os-release not found"

# Lines of each os-release are separated by "|".
for os in 'ID=kali|ID_LIKE=debian' 'ID=manjaro|ID_LIKE=arch' 'ID=artix|ID_LIKE=arch' 'ID=raspbian' \
    'ID=fedora' 'ID=manjaro-arm|ID_LIKE="manjaro arch"'; do
    begin "${os%%|*}"
    IFS='|' read -ra lines <<< "$os"
    os_release "${lines[@]}"
    # Working mirrors, so that a wrongly accepted system would really be changed.
    arch_web
    debian_web trixie
    echo "deb http://deb.debian.org/debian trixie main" > "$TMP/root/etc/apt/sources.list"
    cp "$TMP/root/etc/pacman.d/mirrorlist" "$TMP/original"
    cp "$TMP/root/etc/apt/sources.list" "$TMP/original-apt"
    run --yes
    check "is refused" fails
    check "is not changed" same etc/pacman.d/mirrorlist original
    check "keeps APT sources" same etc/apt/sources.list original-apt
    check "says why" says "ERROR:"
done
