#!/bin/bash
# Ubuntu, Debian and their derivatives. Sourced by tests/run.sh.

SOURCES=etc/apt/sources.list.d/ubuntu.sources

begin "ubuntu deb822"
ubuntu_web; ubuntu_system
run --yes
check "succeeds" ok
sed 's#http://de.archive.ubuntu.com/ubuntu/#http://good.example/pub/ubuntu-archive/#' "$TMP/original" > "$TMP/expected"
check "only the mirror changes" same "$SOURCES" expected
check "makes a backup outside of sources.list.d" backups 1
check "leaves nothing else behind" [ "$(find "$TMP/root/etc/apt/sources.list.d" -type f | wc -l)" -eq 1 ]
check "tells what to run next" says "Run 'sudo apt update'"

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
    check "does not list $host" not_listed "$host.example"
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

begin "unknown ubuntu derivative"
ubuntu_web
os_release 'ID=someos' 'ID_LIKE="ubuntu debian"'
printf 'deb http://repo.someos.example stable main\ndeb http://archive.ubuntu.com/ubuntu noble main\n' > "$TMP/root/etc/apt/sources.list"
run --yes
check "changes the Ubuntu entry" has etc/apt/sources.list "deb http://good.example/pub/ubuntu-archive/ noble main"
check "keeps its own entry" has etc/apt/sources.list "deb http://repo.someos.example stable main"

begin "end-of-life release"
ubuntu_web
os_release 'ID=ubuntu' 'VERSION_CODENAME=lunar'
echo "deb http://archive.ubuntu.com/ubuntu lunar main" > "$TMP/root/etc/apt/sources.list"
run --yes
check "fails" fails
check "explains why" says "end-of-life"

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
