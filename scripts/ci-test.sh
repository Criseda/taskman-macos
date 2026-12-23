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

# A process and everything it started, parents first.
tree() {
    echo "$1"
    for child in $(pgrep -P "$1"); do
        tree "$child"
    done
}

(
    left=${HANG_AFTER:-300}
    while [ "$left" -gt 0 ]; do
        sleep 1
        kill -0 "$tests" 2>/dev/null || exit 0
        left=$((left - 1))
    done
    echo "The tests are still running after ${HANG_AFTER:-300} s. Their threads:"
    # Whatever stands still, make, SwiftPM, the tests or a program they started: all of them are shown.
    pids=$(tree "$tests")
    for pid in $pids; do
        ps -o pid=,ppid=,command= -p "$pid"
        sample "$pid" 1 -mayDie -file /dev/stdout
    done
    # Parents first, so that no test goes on when a program it waits for dies.
    for pid in $pids; do
        kill -9 "$pid" 2>/dev/null
    done
) &
watchdog=$!

wait "$tests"
status=$?
wait "$watchdog"
exit "$status"
