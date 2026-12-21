#!/bin/bash
# Arch Linux and CachyOS. Sourced by tests/run.sh.
# shellcheck disable=SC2016 # $repo and $arch are literal in mirror lists

begin "arch"
arch_web
os_release 'ID=arch'
run --yes
check "succeeds" ok
check "writes the mirror" has etc/pacman.d/mirrorlist 'Server = https://good.example/$repo/os/$arch'
check "puts the fastest first" [ "$(grep -m 1 '^Server' "$TMP/root/etc/pacman.d/mirrorlist")" = 'Server = https://good.example/$repo/os/$arch' ]
check "removes the old one" lacks etc/pacman.d/mirrorlist old.example
check "tells what to run next" says "Run 'sudo pacman -Syyu'"
check "speed-tests with extra.files" grep -q '^https://good.example/extra/os/x86_64/extra.files$' "$TMP/web/.requests"
run --yes
check "a second run with the same result changes nothing" says "already uses these mirrors"
check "and makes no new backup" backups 1
export FAKE_MACHINE=aarch64
run --yes
check "refuses other architectures" fails

begin "cachyos"
cachyos_web; arch_web
run --yes --target both
check "succeeds" ok
check "x86_64" has etc/pacman.d/cachyos-mirrorlist 'Server = https://good.example/cachyos/repo/$arch/$repo'
check "v3" has etc/pacman.d/cachyos-v3-mirrorlist 'Server = https://good.example/cachyos/repo/$arch_v3/$repo'
check "v4" has etc/pacman.d/cachyos-v4-mirrorlist 'Server = https://good.example/cachyos/repo/$arch_v4/$repo'
check "arch" has etc/pacman.d/mirrorlist 'Server = https://good.example/$repo/os/$arch'

begin "cachyos only"
cachyos_web; arch_web
cp "$TMP/root/etc/pacman.d/mirrorlist" "$TMP/original"
run --yes --target=cachyos
check "succeeds with --target=NAME" ok
check "leaves the Arch mirrorlist" same etc/pacman.d/mirrorlist original

begin "cachyos mirror without v3"
cachyos_web
rm -r "$TMP/web/good.example/cachyos/repo/x86_64_v3"
run --yes --target cachyos
check "is not used" lacks etc/pacman.d/cachyos-mirrorlist good.example

begin "cachyos mirror without a repository in pacman.conf"
cachyos_web
printf '[cachyos-core-v3]\nInclude = /etc/pacman.d/cachyos-v3-mirrorlist\n' >> "$TMP/root/etc/pacman.conf"
pacman_db cdn77.cachyos.org/repo/x86_64_v3/cachyos-core-v3/cachyos-core-v3.db
run --yes --target cachyos
check "is not used" lacks etc/pacman.d/cachyos-mirrorlist good.example
check "says which one is missing" says "(no x86_64_v3/cachyos-core-v3/cachyos-core-v3.db)"

begin "cachyos without a terminal"
cachyos_web
run
check "asks for --target" says "--target"
check "fails" fails
