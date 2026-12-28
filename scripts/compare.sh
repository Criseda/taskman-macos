#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
#
# scripts/compare.sh [--short] [NAME...]
#
# Measures P1–P4 and P6 (SPEC.md §5) for TaskMan, Activity Monitor and TMOG, for the README's table (SPEC.md §7), and
# writes build/compare/results.json. Every app is measured in the same way, from outside (docs/benchmarks.md
# "Comparison with other apps"). It opens and closes their windows for about 20 minutes: leave the Mac alone, on mains
# power, unlocked, with no other heavy app open.
#
# NAMEs, all by default:
#   taskman            this commit's release build under its own bundle ID, so with a new user's settings
#   activity-monitor   its CPU page, updating every second
#   tmog               its Processes page, updating every second (`brew install --cask task-manager-tmog`)
#   activity-monitor-default, tmog-default   as they come: every 5 seconds, and the Summary page twice a second.
#                      One launch each, for the note under the table.
# The settings go in as launch arguments, so none of the user's are changed.
#
# --short takes seconds instead of minutes: to try the script, not to publish.
# The single-quoted $names are jq variables:
# shellcheck disable=SC2016
set -euo pipefail
cd "$(dirname "$0")/.."

JQ=/usr/bin/jq
OUT=build/compare
BENCH=.build/release/taskman-bench
DERIVED=$OUT/DerivedData
TASKMAN=$DERIVED/Build/Products/Release/TaskMan.app
NAMES=(taskman activity-monitor tmog activity-monitor-default tmog-default)
LAUNCHES=3 SETTLE=10 WINDOW=60 TIMED=5

if [[ ${1:-} == --short ]]; then
    shift
    LAUNCHES=1 SETTLE=3 WINDOW=5 TIMED=1
fi
(($#)) && NAMES=("$@")

log() { printf '%s\n' "$*" >&2; }
fail() { log "compare: $*"; exit 2; }

# describe NAME: sets the app's window owner, process name and `open` arguments.
describe() {
    case $1 in
        taskman)
            # Bench mode turns the hotkey on, so closing the window leaves TaskMan in the background.
            owner=TaskMan process=TaskMan bundle=$TASKMAN
            arguments=(--env TASKMAN_BENCH=1 "$TASKMAN") ;;
        activity-monitor | activity-monitor-default)
            owner="Activity Monitor" process="Activity Monitor"
            bundle="/System/Applications/Utilities/Activity Monitor.app"
            arguments=("$bundle" --args -SelectedTab 0 -UpdatePeriod 1)
            if [[ $1 == *-default ]]; then arguments=("$bundle" --args -SelectedTab 0 -UpdatePeriod 5); fi ;;
        tmog | tmog-default)
            owner="Task Manager TMOG" process="Task Manager" bundle="/Applications/Task Manager TMOG.app"
            arguments=("$bundle" --args -updateSpeed 2 -defaultStartPage Processes)
            if [[ $1 == *-default ]]; then arguments=("$bundle" --args -updateSpeed 1 -defaultStartPage Summary); fi ;;
        *) fail "unknown app $1 (known: taskman activity-monitor tmog activity-monitor-default tmog-default)" ;;
    esac
}

pid=""
quit() {
    [[ -n $pid ]] || return 0
    # A signal ends TaskMan before it can stop its `nettop`.
    pkill -KILL -P "$pid" -x nettop || true
    kill "$pid" 2>/dev/null || true
    for _ in {1..50}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    kill -9 "$pid" 2>/dev/null || true
    pid=""
    sleep 1
}
trap quit EXIT

# launch: opens the described app and sets pid and film, the times of its window and its first data.
launch() {
    "$BENCH" film "$owner" >"$OUT/film.json" &
    local filming=$!
    sleep 0.3
    open -n "${arguments[@]}"
    wait "$filming" || fail "$owner could not be filmed"
    film=$(<"$OUT/film.json")
    pid=$($JQ .pid <<<"$film")
}

# sysmond collects Activity Monitor's data, as root: `ps` and `top` may read it, to 0.01 s of CPU time.
sysmond_cpu() {
    ps -axo cputime=,comm= | awk '/\/sysmond$/ { n = split($1, t, ":"); s = 0; for (i = 1; i <= n; i++) s = s * 60 + t[i]; print s; exit }'
}
# cpu SECONDS: {"cpu": % of one core, "sysmond": the same of sysmond} over the next SECONDS.
cpu() {
    local a b c d
    a=$("$BENCH" cputime "$pid") c=$(sysmond_cpu)
    sleep "$1"
    b=$("$BENCH" cputime "$pid") d=$(sysmond_cpu)
    awk -v a="$a" -v b="$b" -v c="$c" -v d="$d" 'BEGIN { split(a, x, " "); split(b, y, " "); t = y[2] - x[2]
        printf "{\"cpu\": %.2f, \"sysmond\": %.2f}\n", (y[1] - x[1]) / t * 100, (d - c) / (t / 1e9) * 100 }'
}
# memory: the median of 5 readings of the footprint, in MiB, with that of the `nettop` TaskMan runs.
memory() {
    local child
    child=$(pgrep -P "$pid" | paste -sd ' ' - || true)
    for i in 1 2 3 4 5; do
        ((i == 1)) || sleep 1
        # shellcheck disable=SC2086  # several pids
        footprint -f bytes --noCategories "$pid" $child |
            awk '/phys_footprint:/ { sum += $2 } END { printf "%.1f\n", sum / 1048576 }'
    done | sort -n | sed -n 3p
}
# close_window: as a click on its red button does.
close_window() {
    osascript - "$pid" >/dev/null <<'EOF'
on run arguments
    tell application "System Events"
        set target to first process whose unix id is ((item 1 of arguments) as integer)
        click (first button of window 1 of target whose subrole is "AXCloseButton")
    end tell
end run
EOF
    sleep 1
    kill -0 "$pid" 2>/dev/null || fail "$owner quit when its window closed"
}

mkdir -p "$OUT"
: >"$OUT/runs.jsonl"
log "compare: building"
swift build -c release --product taskman-bench >"$OUT/swift-build.log" 2>&1 || fail "taskman-bench did not build ($OUT/swift-build.log)"
if [[ " ${NAMES[*]} " == *" taskman "* ]]; then
    xcodebuild -project TaskMan.xcodeproj -scheme TaskMan -configuration Release \
        -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" -packageAuthorizationProvider netrc \
        -onlyUsePackageVersionsFromResolvedFile PRODUCT_BUNDLE_IDENTIFIER=io.github.criseda.taskman.compare build \
        >"$OUT/xcodebuild.log" 2>&1 || fail "TaskMan did not build ($OUT/xcodebuild.log)"
fi
grep -q "AC Power" <<<"$(pmset -g batt)" || log "compare: warning: not on mains power"
for name in "${NAMES[@]}"; do
    describe "$name"
    [[ -d $bundle ]] || fail "$bundle is not there"
    if pgrep -xq "$process"; then fail "$owner is running; quit it first"; fi
done

run() { $JQ -nc --arg name "$1" --arg kind "$2" --argjson value "$3" '{$name, $kind, $value}' >>"$OUT/runs.jsonl"; log "  $1 $2 $3"; }

# P6, in turns, so that a change in the Mac's speed meets every app alike. The first launch of each is not counted.
log "compare: launches"
for ((round = 0; round <= TIMED; round++)); do
    for name in "${NAMES[@]}"; do
        [[ $name != *-default ]] || continue
        describe "$name"
        launch
        ((round == 0)) || run "$name" launch "$film"
        quit
    done
done

log "compare: $LAUNCHES × $WINDOW s with the window open, then $WINDOW s with it closed"
for ((round = 1; round <= LAUNCHES; round++)); do
    for name in "${NAMES[@]}"; do
        if [[ $name == *-default ]] && ((round > 1)); then continue; fi
        describe "$name"
        launch
        sleep "$SETTLE"
        run "$name" open "$(cpu "$WINDOW")"
        run "$name" openMemory "$(memory)"
        if ((round == LAUNCHES)) || [[ $name == *-default ]]; then
            close_window
            sleep "$SETTLE"
            run "$name" closed "$(cpu "$WINDOW")"
            run "$name" closedMemory "$(memory)"
        fi
        quit
    done
done

version() { defaults read "$1/Contents/Info" CFBundleShortVersionString; }
$JQ -s --arg date "$(date +%F)" --arg machine "$(sysctl -n hw.model)" --arg os "$(sw_vers -productVersion)" \
    --arg commit "$(git rev-parse --short HEAD)$([[ -z $(git status --porcelain -- App Sources) ]] || echo -dirty)" \
    --arg am "$(version "/System/Applications/Utilities/Activity Monitor.app")" \
    --arg tmog "$(version "/Applications/Task Manager TMOG.app" 2>/dev/null || true)" '
    def median: sort | if length == 0 then null elif length % 2 == 1 then .[length / 2 | floor]
        else (.[length / 2 - 1] + .[length / 2]) / 2 end | if . then . * 100 | round / 100 else . end;
    {date: $date, machine: $machine, os: $os, versions: {taskman: $commit, "activity-monitor": $am, tmog: $tmog},
     apps: (group_by(.name) | map({key: .[0].name, value: (
        def of($kind): map(select(.kind == $kind) | .value);
        {P1: (of("closed") | map(.cpu) | median), P1sysmond: (of("closed") | map(.sysmond) | median),
         P2: (of("closedMemory") | median),
         P3: (of("open") | map(.cpu) | median), P3runs: (of("open") | map(.cpu)),
         P3sysmond: (of("open") | map(.sysmond) | median),
         P4: (of("openMemory") | median), P4runs: of("openMemory"),
         P6window: (of("launch") | map(.window) | median), P6data: (of("launch") | map(.data) | median),
         P6runs: (of("launch") | map(.data))})}) | from_entries)}' "$OUT/runs.jsonl" >"$OUT/results.json"
$JQ -r '["app", "P1 %", "P2 MiB", "P3 %", "P4 MiB", "P6 ms", "sysmond open/closed %"],
    (.apps | to_entries[] | [.key, .value.P1, .value.P2, .value.P3, .value.P4, .value.P6data,
        "\(.value.P3sysmond) / \(.value.P1sysmond)"]) | map(. // "—" | tostring) | @tsv' "$OUT/results.json" |
    column -t -s $'\t' >&2
