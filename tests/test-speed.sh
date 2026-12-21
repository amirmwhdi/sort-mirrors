#!/bin/bash
# Sorting by download speed. Sourced by tests/run.sh.

SPEED_SOURCES=etc/apt/sources.list.d/ubuntu.sources

# Fifteen mirrors: the further away (higher latency), the faster the download.
many_mirrors() {
    local i
    for i in $(seq 1 15); do
        apt_mirror "m$i.example/ubuntu" noble amd64
        setting "m$i.example" latency "0.$(printf '%02d' "$i")0000"
        setting "m$i.example" speed "$((i * 1000000 + 20000000))"
        launchpad_row "http://m$i.example/ubuntu/" UP
    done
}

# Number of speed tests of a host. The fixtures have no Contents file, so each test
# first asks for it, gets a 404 and then downloads Packages.xz.
speed_requests() { grep -c "^http://$1/.*/Packages.xz$" "$TMP/web/.requests"; }

# The mirrors in the result table, in order.
ranking() { sed -n '/=== Fastest/,/^$/p' "$TMP/output" | grep -o 'http://[^ ]*' | tr '\n' ' '; }

begin "sorted by download speed"
ubuntu_web; ubuntu_system
many_mirrors
run --yes
check "succeeds" ok
check "chooses the fastest download, not the lowest latency" has "$SPEED_SOURCES" "URIs: http://m15.example/ubuntu/"
check "lists the mirrors by speed" bash -c '[[ "$1" == "http://m15.example/ubuntu/ http://m14.example/ubuntu/ http://m13.example/ubuntu/ "* ]]' _ "$(ranking)"
check "speed-tests a distant slow mirror once" [ "$(speed_requests m1.example)" -eq 1 ]
check "speed-tests the fastest twice" [ "$(speed_requests m15.example)" -eq 2 ]
check "speed-tests the tenth fastest twice" [ "$(speed_requests m6.example)" -eq 2 ]
check "does not speed-test the eleventh twice" [ "$(speed_requests m5.example)" -eq 1 ]
check "says how many were tested" says "Testing the download speed of 17 mirrors, one at a time"

begin "limit"
ubuntu_web; ubuntu_system
many_mirrors
run --yes --limit 3
check "succeeds" ok
check "tests only the closest mirrors" [ "$(speed_requests m15.example)" -eq 0 ]
check "chooses the fastest of them" has "$SPEED_SOURCES" "URIs: http://m3.example/ubuntu/"
check "says so" says "Only the 3 with the lowest latency"
run --yes -l3
check "-l3 works" says "Only the 3 with the lowest latency"
run --yes --limit 0
check "rejects 0" fails
run --yes --limit x
check "rejects words" fails

begin "speed-test file"
ubuntu_web; ubuntu_system
web good.example/pub/ubuntu-archive/dists/noble/Contents-amd64.gz "SIZE:50000000"
setting good.example speed 2000000
apt_mirror fallback.example/ubuntu noble amd64
setting fallback.example speed 50000000
launchpad_row http://fallback.example/ubuntu/ UP
run --yes
check "uses the large file when the mirror has it" \
    grep -q '^http://good.example/pub/ubuntu-archive/dists/noble/Contents-amd64.gz$' "$TMP/web/.requests"
check "falls back to the package list" [ "$(speed_requests archive.ubuntu.com)" -ge 1 ]
check "compares the speeds directly" has "$SPEED_SOURCES" "URIs: http://fallback.example/ubuntu/"
check "marks mirrors tested with the smaller file" says "(tested with a smaller file)"

begin "pages instead of the test file"
ubuntu_web; ubuntu_system
# A large HTML page, so that only its type gives it away.
apt_mirror page.example/ubuntu noble amd64
web page.example/ubuntu/dists/noble/Contents-amd64.gz "SIZE:500000 html"
apt_mirror tiny.example/ubuntu noble amd64
web tiny.example/ubuntu/dists/noble/Contents-amd64.gz "x"
for host in page tiny; do
    setting "$host.example" speed 500000
    setting "$host.example" latency 0.010000
    launchpad_row "http://$host.example/ubuntu/" UP
done
run --yes
check "succeeds" ok
check "do not win with a false speed" has "$SPEED_SOURCES" "URIs: http://good.example/pub/ubuntu-archive/"
check "an HTML page falls back to the package list" \
    grep -q '^http://page.example/ubuntu/dists/noble/main/binary-amd64/Packages.xz$' "$TMP/web/.requests"
check "a tiny file falls back to the package list" \
    grep -q '^http://tiny.example/ubuntu/dists/noble/main/binary-amd64/Packages.xz$' "$TMP/web/.requests"

begin "slow first byte"
ubuntu_web; ubuntu_system
apt_mirror far.example/ubuntu noble amd64
setting far.example latency 3.000000
setting far.example speed 30000000
launchpad_row http://far.example/ubuntu/ UP
run --yes
check "still gets a full test and wins" has "$SPEED_SOURCES" "URIs: http://far.example/ubuntu/"

begin "speed test cut off"
ubuntu_web; ubuntu_system
apt_mirror slow.example/ubuntu noble amd64
web slow.example/ubuntu/dists/noble/Contents-amd64.gz "SIZE:50000000"
setting slow.example speed 100000
launchpad_row http://slow.example/ubuntu/ UP
run --yes
check "counts as a slow result, not a failure" says "slow.example/ubuntu/"
check "does not win" lacks "$SPEED_SOURCES" "slow.example"

begin "no download works"
ubuntu_web; ubuntu_system
setting good.example speed 0
setting archive.ubuntu.com speed 0
run --yes
check "fails" fails
check "says why" says "No mirror could be downloaded from"
check "reports each failure" says "Skipping http://good.example/pub/ubuntu-archive/ (the speed test failed)"
check "changes nothing" same "$SPEED_SOURCES" original
