#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-only
# `make test` for CI. A test run that stands still says nothing about where, so after HANG_AFTER seconds this
# prints the threads of the test process and stops it.
set -u
cd "$(dirname "$0")/.."

# Build first, so that the limit covers the tests alone.
swift build --build-tests || exit 1

make test &
tests=$!

(
    left=${HANG_AFTER:-300}
    while [ "$left" -gt 0 ]; do
        sleep 1
        kill -0 "$tests" 2>/dev/null || exit 0
        left=$((left - 1))
    done
    echo "The tests are still running after ${HANG_AFTER:-300} s. Their threads:"
    for pid in $(pgrep -f 'swiftpm-testing|TaskManPackageTests'); do
        ps -o pid=,command= -p "$pid"
        sample "$pid" 3 -mayDie -file /dev/stdout
        pkill -9 -P "$pid" # its children, which would outlive it
        kill -9 "$pid"
    done
) &
watchdog=$!

wait "$tests"
status=$?
wait "$watchdog"
exit "$status"
