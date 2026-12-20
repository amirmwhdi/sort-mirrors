#!/bin/bash
# Runs sort-mirrors.sh against a fake system root and a fake web. Needs no network or root.
# shellcheck disable=SC2016 # $repo and $arch are literal in mirror lists

set -u
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$TESTS_DIR/../sort-mirrors.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkdir "$TMP/bin"
cp "$TESTS_DIR/bin/curl" "$TMP/bin/curl"
printf '#!/bin/bash\necho "${FAKE_ARCH:-amd64}"\n' > "$TMP/bin/dpkg"
printf '#!/bin/bash\necho "${FAKE_MACHINE:-x86_64}"\n' > "$TMP/bin/uname"
chmod +x "$TMP"/bin/*
export PATH="$TMP/bin:$PATH"

passed=0 failed=0 test_name=""

begin() {
    test_name="$1"
    rm -rf "$TMP/root" "$TMP/web"
    mkdir -p "$TMP/root/etc/apt/sources.list.d" "$TMP/root/etc/pacman.d" "$TMP/web"
    export SORT_MIRRORS_ROOT="$TMP/root" FAKE_WEB="$TMP/web"
    unset FAKE_ARCH FAKE_MACHINE
}

check() {
    local label="$1"
    shift
    if "$@"; then
        passed=$((passed + 1))
    else
        failed=$((failed + 1))
        echo "FAIL: $test_name: $label"
        sed 's/^/    | /' "$TMP/output"
    fi
}

run() { bash "$SCRIPT" "$@" > "$TMP/output" 2>&1 < /dev/null; status=$?; }
ok() { [ "$status" -eq 0 ]; }
fails() { [ "$status" -eq 1 ]; }
says() { grep -qF -- "$1" "$TMP/output"; }
has() { grep -qxF -- "$2" "$TMP/root/$1"; }
lacks() { ! grep -qF -- "$2" "$TMP/root/$1"; }
same() { cmp -s "$TMP/root/$1" "$TMP/$2"; }
backups() { [ "$(find "$TMP/root/var/backups" -type f 2>/dev/null | wc -l)" -eq "$1" ]; }

os_release() { printf '%s\n' "$@" > "$TMP/root/etc/os-release"; }

# web HOST/PATH [CONTENT] [DATE]
web() {
    mkdir -p "$(dirname "$TMP/web/$1")"
    printf "${2:-Origin: Test\n}" > "$TMP/web/$1"
    touch -d "${3:-2026-01-02}" "$TMP/web/$1"
}
setting() { mkdir -p "$TMP/web/$1"; echo "$3" > "$TMP/web/$1/.$2"; }

# apt_mirror HOST/PATH RELEASE ARCH [DATE]
apt_mirror() {
    local suite
    web "$1/dists/$2/main/binary-$3/Release" "Architecture: $3\n" "${4:-}"
    web "$1/dists/$2/main/binary-$3/Packages.xz" "packages" "${4:-}"
    for suite in "$2" "$2-updates" "$2-backports"; do
        web "$1/dists/$suite/Release" "Origin: Test\n" "${4:-}"
    done
}
DB='\x1f\x8b\x08\x00data'

launchpad_row() {
    printf '<tr>\n<td><a href="%s">http</a></td>\n<td><span class="distromirrorstatus%s">x</span></td>\n</tr>\n' "$1" "$2" \
        >> "$TMP/web/launchpad.net/ubuntu/+archivemirrors"
}
ubuntu_web() {
    mkdir -p "$TMP/web/launchpad.net/ubuntu"
    apt_mirror archive.ubuntu.com/ubuntu noble amd64
    apt_mirror good.example/pub/ubuntu-archive noble amd64
    setting good.example speed 9000000
    launchpad_row http://good.example/pub/ubuntu-archive/ UP
}
debian_web() {
    apt_mirror deb.debian.org/debian "$1" amd64
    apt_mirror good.example/debian "$1" amd64
    setting good.example speed 9000000
    web www.debian.org/mirror/list-full \
        'Packages over HTTP: <tt><a rel="nofollow" href="http://good.example/debian/">/debian/</a>\n'
}
arch_web() {
    local host
    for host in geo.mirror.pkgbuild.com good.example; do
        web "$host/core/os/x86_64/core.db" "$DB" "1 hour ago"
        web "$host/extra/os/x86_64/extra.db" "$DB" "1 hour ago"
    done
    setting good.example speed 9000000
    web archlinux.org/mirrorlist/index '#Server = https://good.example/$repo/os/$arch\n'
    echo 'Server = https://old.example/$repo/os/$arch' > "$TMP/root/etc/pacman.d/mirrorlist"
}
cachyos_web() {
    local host level
    for host in cdn77.cachyos.org/repo good.example/cachyos/repo; do
        web "$host/x86_64/cachyos/cachyos.db" "$DB" "1 hour ago"
        for level in v3 v4; do
            web "$host/x86_64_$level/cachyos-$level/cachyos-$level.db" "$DB" "1 hour ago"
        done
    done
    setting good.example speed 9000000
    web packages.cachyos.org/mirrors '<a href="https://good.example/cachyos/repo/">x</a><a href="https://cachyos.org/">x</a>\n'
    os_release 'ID=cachyos' 'PRETTY_NAME="CachyOS"'
    for level in "" -v3 -v4; do
        echo 'Server = https://old.example/repo/$arch/$repo' > "$TMP/root/etc/pacman.d/cachyos$level-mirrorlist"
    done
    printf '[cachyos-v3]\nInclude = /etc/pacman.d/cachyos-v3-mirrorlist\n' > "$TMP/root/etc/pacman.conf"
}

UBUNTU_SOURCES='# My comment
Types: deb
URIs: http://de.archive.ubuntu.com/ubuntu/
Suites: noble noble-updates noble-backports
Components: main universe
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: http://security.ubuntu.com/ubuntu/
Suites: noble-security
Components: main universe

Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: noble
Components: stable
'
ubuntu_system() {
    os_release 'ID=ubuntu' 'PRETTY_NAME="Ubuntu 24.04"' 'VERSION_CODENAME=noble'
    printf '%s' "$UBUNTU_SOURCES" > "$TMP/root/etc/apt/sources.list.d/ubuntu.sources"
    printf '%s' "$UBUNTU_SOURCES" > "$TMP/original"
}
SOURCES=etc/apt/sources.list.d/ubuntu.sources

# ---------------------------------------------------------------------- Ubuntu

begin "ubuntu deb822"
ubuntu_web; ubuntu_system
run --yes
check "succeeds" ok
check "only the mirror changes" diff -q \
    <(sed 's#http://de.archive.ubuntu.com/ubuntu/#http://good.example/pub/ubuntu-archive/#' "$TMP/original") "$TMP/root/$SOURCES"
check "makes a backup outside of sources.list.d" backups 1
check "leaves nothing else behind" [ "$(find "$TMP/root/etc/apt/sources.list.d" -type f | wc -l)" -eq 1 ]

apt_mirror other.example/ubuntu noble amd64
setting other.example speed 99000000
launchpad_row http://other.example/ubuntu/ UP
run --yes
check "replaces a mirror it chose before" has "$SOURCES" "URIs: http://other.example/ubuntu/"
check "keeps the first backup" backups 2
first=$(bash "$SCRIPT" --list-backups | head -n 1)
run --yes --restore "$first"
check "restores the original" same "$SOURCES" original
run --yes --restore
check "restoring again undoes the restore" has "$SOURCES" "URIs: http://other.example/ubuntu/"

begin "broken mirrors"
ubuntu_web; ubuntu_system
setting down.example down 1
mkdir -p "$TMP/web/missing.example"
apt_mirror partial.example/ubuntu noble amd64
rm "$TMP/web/partial.example/ubuntu/dists/noble-updates/Release"
apt_mirror html.example/ubuntu noble amd64
web html.example/ubuntu/dists/noble/Release "<html>Welcome</html>"
apt_mirror stale.example/ubuntu noble amd64 2025-01-01
apt_mirror behind.example/ubuntu noble amd64
for host in partial html stale behind; do setting "$host.example" speed 99000000; done
for host in down missing partial html stale; do launchpad_row "http://$host.example/ubuntu/" UP; done
launchpad_row http://behind.example/ubuntu/ SIXHOURSBEHIND
run --yes
check "succeeds" ok
check "chooses the working mirror" has "$SOURCES" "URIs: http://good.example/pub/ubuntu-archive/"
check "reports the stale mirror" says "stale.example/ubuntu/ (out of date)"
check "ignores mirrors that Launchpad calls outdated" lacks "$SOURCES" "behind.example"
for host in down missing partial html stale behind; do
    check "does not list $host" bash -c '! sed -n "/=== Fastest/,/^---/p" "$1" | grep -q "$2.example"' _ "$TMP/output" "$host"
done

begin "ubuntu one-line format"
ubuntu_web; ubuntu_system
rm "$TMP/root/$SOURCES"
cat > "$TMP/root/etc/apt/sources.list" << 'EOF'
# deb http://archive.ubuntu.com/ubuntu noble main
deb [arch=amd64 signed-by=/k.gpg] http://archive.ubuntu.com/ubuntu noble main restricted
deb http://archive.ubuntu.com/ubuntu noble-updates main
deb http://archive.ubuntu.com/ubuntu noble-security main
deb https://ppa.launchpadcontent.net/a/b/ubuntu noble main
EOF
run --yes
check "keeps options" has etc/apt/sources.list "deb [arch=amd64 signed-by=/k.gpg] http://good.example/pub/ubuntu-archive/ noble main restricted"
check "changes updates" has etc/apt/sources.list "deb http://good.example/pub/ubuntu-archive/ noble-updates main"
check "keeps security" has etc/apt/sources.list "deb http://archive.ubuntu.com/ubuntu noble-security main"
check "keeps PPAs" has etc/apt/sources.list "deb https://ppa.launchpadcontent.net/a/b/ubuntu noble main"
check "keeps comments" has etc/apt/sources.list "# deb http://archive.ubuntu.com/ubuntu noble main"

begin "no changes unless asked"
ubuntu_web; ubuntu_system
run --dry-run
check "dry run succeeds" ok
check "dry run shows the change" says "+URIs: http://good.example/pub/ubuntu-archive/"
check "dry run changes nothing" same "$SOURCES" original
run
check "no answer means no" same "$SOURCES" original
check "no backup is made" backups 0

begin "failed backup"
ubuntu_web; ubuntu_system
mkdir -p "$TMP/root/var"
touch "$TMP/root/var/backups"
run --yes
check "fails" fails
check "changes nothing" same "$SOURCES" original

begin "ubuntu on arm64"
ubuntu_web
export FAKE_ARCH=arm64
apt_mirror ports.ubuntu.com/ubuntu-ports noble arm64
apt_mirror arm.example/ubuntu-ports noble arm64
setting arm.example speed 9000000
launchpad_row http://arm.example/ubuntu-ports/ UP
os_release 'ID=ubuntu' 'VERSION_CODENAME=noble'
echo "deb http://ports.ubuntu.com/ubuntu-ports noble main" > "$TMP/root/etc/apt/sources.list"
run --yes
check "uses a ports mirror" has etc/apt/sources.list "deb http://arm.example/ubuntu-ports/ noble main"

begin "linux mint"
ubuntu_web
os_release 'ID=linuxmint' 'VERSION_CODENAME=xia' 'UBUNTU_CODENAME=noble'
MINT=etc/apt/sources.list.d/official-package-repositories.list
printf 'deb http://packages.linuxmint.com xia main\ndeb http://archive.ubuntu.com/ubuntu noble main\n' > "$TMP/root/$MINT"
run --yes
check "changes the Ubuntu entry" has "$MINT" "deb http://good.example/pub/ubuntu-archive/ noble main"
check "keeps the Mint entry" has "$MINT" "deb http://packages.linuxmint.com xia main"

begin "end-of-life release"
ubuntu_web
os_release 'ID=ubuntu' 'VERSION_CODENAME=lunar'
echo "deb http://archive.ubuntu.com/ubuntu lunar main" > "$TMP/root/etc/apt/sources.list"
run --yes
check "fails" fails
check "explains why" says "end-of-life"

# ---------------------------------------------------------------------- Debian

begin "debian"
debian_web trixie
os_release 'ID=debian' 'VERSION_CODENAME=trixie'
cat > "$TMP/root/etc/apt/sources.list" << 'EOF'
deb http://deb.debian.org/debian/ trixie main non-free-firmware
deb http://security.debian.org/debian-security trixie-security main
EOF
run --yes
check "succeeds" ok
check "keeps the components" has etc/apt/sources.list "deb http://good.example/debian/ trixie main non-free-firmware"
check "keeps security" has etc/apt/sources.list "deb http://security.debian.org/debian-security trixie-security main"
check "adds no entries" [ "$(wc -l < "$TMP/root/etc/apt/sources.list")" -eq 2 ]

begin "debian unstable"
debian_web sid
rm -r "$TMP"/web/*/debian/dists/sid-*
os_release 'ID=debian' 'VERSION_CODENAME=forky'
echo "deb http://deb.debian.org/debian sid main" > "$TMP/root/etc/apt/sources.list"
run --yes
check "stays on sid" has etc/apt/sources.list "deb http://good.example/debian/ sid main"

begin "lmde"
debian_web trixie
os_release 'ID=linuxmint' 'VERSION_CODENAME=gigi' 'DEBIAN_CODENAME=trixie'
echo "deb https://deb.debian.org/debian trixie main" > "$TMP/root/etc/apt/sources.list"
run --yes
check "uses a Debian mirror" has etc/apt/sources.list "deb http://good.example/debian/ trixie main"

begin "offline"
os_release 'ID=debian' 'VERSION_CODENAME=trixie'
echo "deb http://deb.debian.org/debian trixie main" > "$TMP/root/etc/apt/sources.list"
cp "$TMP/root/etc/apt/sources.list" "$TMP/original"
run --yes
check "fails" fails
check "changes nothing" same etc/apt/sources.list original

# ------------------------------------------------------------- Arch and CachyOS

begin "arch"
arch_web
os_release 'ID=arch'
run --yes
check "succeeds" ok
check "writes the mirror" has etc/pacman.d/mirrorlist 'Server = https://good.example/$repo/os/$arch'
check "puts the fastest first" [ "$(grep -m 1 -c good.example <(grep -m 1 Server "$TMP/root/etc/pacman.d/mirrorlist"))" -eq 1 ]
check "removes the old one" lacks etc/pacman.d/mirrorlist old.example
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

begin "cachyos mirror without v3"
cachyos_web
rm -r "$TMP/web/good.example/cachyos/repo/x86_64_v3"
run --yes --target cachyos
check "is not used" lacks etc/pacman.d/cachyos-mirrorlist good.example

begin "cachyos without a terminal"
cachyos_web
run
check "asks for --target" says "--target"
check "fails" fails

# ---------------------------------------------------------------- unsupported

for id in kali manjaro artix raspbian fedora; do
    begin "$id"
    os_release "ID=$id"
    echo "deb http://deb.debian.org/debian trixie main" > "$TMP/root/etc/apt/sources.list"
    echo 'Server = https://old.example/$repo/$arch' > "$TMP/root/etc/pacman.d/mirrorlist"
    cp "$TMP/root/etc/pacman.d/mirrorlist" "$TMP/original"
    run --yes
    check "is refused" fails
    check "is not changed" same etc/pacman.d/mirrorlist original
done

echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
