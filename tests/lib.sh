#!/bin/bash
# Test helpers: a fake system root, a fake web served by tests/bin/curl, and checks.
# shellcheck disable=SC2016 # $repo and $arch are literal in mirror lists

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$TESTS_DIR/../sort-mirrors.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkdir "$TMP/bin"
cp "$TESTS_DIR/bin/curl" "$TMP/bin/curl"
cat > "$TMP/bin/dpkg" << 'EOF'
#!/bin/bash
if [ "$1" = "--print-foreign-architectures" ]; then
    [ -z "${FAKE_FOREIGN:-}" ] || echo "$FAKE_FOREIGN"
else
    echo "${FAKE_ARCH:-amd64}"
fi
EOF
printf '#!/bin/bash\necho "${FAKE_MACHINE:-x86_64}"\n' > "$TMP/bin/uname"
chmod +x "$TMP"/bin/*
export PATH="$TMP/bin:$PATH"

passed=0 failed=0 test_name="" status=0

# ---------------------------------------------------------------- test steps

begin() {
    test_name="$1"
    rm -rf "$TMP/root" "$TMP/web"
    mkdir -p "$TMP/root/etc/apt/sources.list.d" "$TMP/root/etc/pacman.d" "$TMP/web"
    export SORT_MIRRORS_ROOT="$TMP/root" FAKE_WEB="$TMP/web"
    unset FAKE_ARCH FAKE_FOREIGN FAKE_MACHINE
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
        # Annotations are visible on GitHub without signing in.
        [ "${GITHUB_ACTIONS:-}" != "true" ] || echo "::error title=$test_name::$label"
    fi
}

summary() {
    echo "$passed passed, $failed failed"
    [ "$failed" -eq 0 ]
}

run() { bash "$SCRIPT" "$@" > "$TMP/output" 2>&1 < /dev/null; status=$?; }
ok() { [ "$status" -eq 0 ]; }
fails() { [ "$status" -eq 1 ]; }
says() { grep -qF -- "$1" "$TMP/output"; }
has() { grep -qxF -- "$2" "$TMP/root/$1"; }
lacks() { ! grep -qF -- "$2" "$TMP/root/$1"; }
same() { [ "$(cksum < "$TMP/root/$1")" = "$(cksum < "$TMP/$2")" ]; }
backups() { [ "$(find "$TMP/root/var/backups" -type f 2>/dev/null | wc -l)" -eq "$1" ]; }
not_listed() { ! sed -n '/=== Fastest/,/^---/p' "$TMP/output" | grep -qF -- "$1"; }

os_release() { printf '%s\n' "$@" > "$TMP/root/etc/os-release"; }

# ------------------------------------------------------------------ fake web

# web HOST/PATH [CONTENT] [DATE]
web() {
    mkdir -p "$(dirname "$TMP/web/$1")"
    printf "${2:-Origin: Test\n}" > "$TMP/web/$1"
    touch -d "${3:-2026-01-02}" "$TMP/web/$1"
}

# setting HOST NAME VALUE, see tests/bin/curl
setting() { mkdir -p "$TMP/web/$1"; echo "$3" > "$TMP/web/$1/.$2"; }

# apt_mirror HOST/PATH RELEASE ARCH [DATE]
apt_mirror() {
    local suite
    web "$1/dists/$2/main/binary-$3/Release" "Architecture: $3\n" "${4:-}"
    web "$1/dists/$2/main/binary-$3/Packages.xz" "SIZE:10000000" "${4:-}"
    for suite in "$2" "$2-updates" "$2-backports"; do
        web "$1/dists/$suite/Release" "Origin: Test\n" "${4:-}"
    done
}

# pacman_db HOST/PATH: a gzip-like package database changed an hour ago
pacman_db() { web "$1" '\x1f\x8b\x08\x00data' "1 hour ago"; }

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
        pacman_db "$host/core/os/x86_64/core.db"
        pacman_db "$host/extra/os/x86_64/extra.db"
        web "$host/extra/os/x86_64/extra.files" "SIZE:50000000"
    done
    setting good.example speed 9000000
    web archlinux.org/mirrorlist/index '#Server = https://good.example/$repo/os/$arch\n'
    echo 'Server = https://old.example/$repo/os/$arch' > "$TMP/root/etc/pacman.d/mirrorlist"
}

cachyos_web() {
    local host level
    for host in cdn77.cachyos.org/repo good.example/cachyos/repo; do
        pacman_db "$host/x86_64/cachyos/cachyos.db"
        web "$host/x86_64/cachyos/cachyos.files" "SIZE:6000000"
        for level in v3 v4; do
            pacman_db "$host/x86_64_$level/cachyos-$level/cachyos-$level.db"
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

# --------------------------------------------------------------- fake system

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

# Writes a DEB822 Ubuntu system, and a copy of its sources to $TMP/original.
ubuntu_system() {
    os_release 'ID=ubuntu' 'PRETTY_NAME="Ubuntu 24.04"' 'VERSION_CODENAME=noble'
    printf '%s' "$UBUNTU_SOURCES" > "$TMP/root/etc/apt/sources.list.d/ubuntu.sources"
    printf '%s' "$UBUNTU_SOURCES" > "$TMP/original"
}
