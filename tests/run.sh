#!/bin/bash
# Runs sort-mirrors.sh against a fake system root and a fake web. Needs no network or root.
# Usage: tests/run.sh [TEST_FILE]...   (default: all tests/test-*.sh)

set -u

# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

if [ "$#" -eq 0 ]; then
    set -- "$TESTS_DIR"/test-*.sh
fi
for file in "$@"; do
    # shellcheck source=/dev/null
    source "$file"
done
summary
