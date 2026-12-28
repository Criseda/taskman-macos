#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
#
# scripts/bench.sh [ID...]   (`make bench` runs it with no IDs)
#
# Measures the budgets of SPEC.md §5 and writes bench.json (format in docs/benchmarks.md). With no IDs it runs every
# automated budget, P1–P7, P9 and P10, in about 8 minutes, before each release (rule 2, AGENTS.md); P8 is
# manual (docs/checks.md). P3 and P4 come from 3 launches of 60 s (6 when P3 lands near its budget): launches
# differ far more than a longer window would fix (docs/benchmarks.md). Exits non-zero if a budget is missed,
# or if a budget is pending that may not be (ALLOWED_PENDING below).
#
# Every run is also kept as bench/history/<commit>.json (gitignored); a run of some budgets adds to the commit's
# file. The before/after table compares with the latest result of main, usually the last release's: the newest
# run, by this method (`mode`), on the same machine, macOS build and Xcode, of a tree that is a commit of
# origin/main (a branch squash-merged without changes has its main commit's tree, so its last run counts). A
# budget without such a result has no before. The comparison is information: only a missed budget fails the run.
#
# Run on the reference machine (SPEC.md §5), on mains power, with no other heavy apps open, and leave the
# Mac alone while it runs: the app's window must stay visible.
#
# Result kinds in bench.json:
#   pass / miss  value under / not under the budget. A miss with "value": null means nothing was measured.
#   baseline     P3, P4 and P6 while the app renders no data (bench mode's `rendersData` is false, until
#                ticket 5): an empty window says little about the budget, so the result is recorded but not
#                judged. A baseline over its budget is still a miss: rendering data can only add cost.
#   pending      the app lacks what the budget measures; listed with the reason. SPEC.md §8: v1 cannot ship
#                with any budget pending.
#
# How each budget is measured (docs/benchmarks.md); MiB are 2^20 bytes, as footprint and Activity
# Monitor count them:
#   P5   taskman-bench --json.
#   P10  the Release app zipped with ditto, as the release zip is made.
#   P6   5 launches through Launch Services, after one untimed launch: from signpost `launch` to `firstData`
#        (to `firstFrame` while the app renders no data); median, with the max alongside. Both ends are recorded.
#   P3   3 launches, after one untimed launch unless P6 ran: window open, 10 s after the first data, the CPU
#        time the app and its `nettop` used over 60 s divided by the time elapsed (`taskman-bench cputime`). The median of the
#        launches, with min, max and each launch's value; when it lands within NEAR points of the budget, 3 more
#        launches and the median of all 6.
#   P4   the same launches, at the end of each one's 60 s (or as long a wait without P3): the median of 5
#        readings of footprint's phys_footprint, 2 s apart; the median of the launches, with min and max.
#   P1   in the last launch, window closed (SIGUSR1 in bench mode), after 10 s: the mean of top's 1 s samples
#        over 60 s, first two dropped (SPEC.md §5; moving it to CPU time is ticket 10's to propose).  P2: as P4,
#        after P1 or as long a wait.
#   P7   5 times: `taskman-bench post-hotkey` → signpost `windowVisible`, with the window closed before each;
#        median, with the max alongside.
#   P9   a launch for each page that updates, which updates every P9_INTERVAL_MS instead of every second (bench mode): the
#        objects the app holds (`heap`) every P9_STEP updates; the trend in objects per update, of the worst page.
# The single-quoted $names are jq variables, and `measure` calls top_cpu and cpu_percent:
# shellcheck disable=SC2016,SC2329
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO"
HISTORY=${BENCH_HISTORY:-$REPO/bench/history}

JQ=/usr/bin/jq  # ships with macOS
OUT=build/bench
APP=build/DerivedData/Build/Products/Release/TaskMan.app
BENCH=.build/release/taskman-bench
RESULTS=$OUT/results.jsonl
PENDING=$OUT/pending.jsonl
ALL=(P5 P10 P6 P3 P4 P1 P2 P7 P9)
# The measurement method, recorded as `mode`: history compares only results of the same method. 5-minute `top`
# averages ("full") and their 60 s version ("quick") were replaced on 2026-12-19 (the maintainer's approval).
mode=launches
LAUNCHES=3     # for P3 and P4
MORE=3         # added when P3 lands within NEAR points of its budget
NEAR=0.2       # percentage points, about one launch's spread: 1.72–2.23 % for one build, 4 launches
P3_SECONDS=60
P1_SECONDS=60
P9_PAGES=(processes details performance)
P9_INTERVAL_MS=30
P9_FIRST=300   # updates before the first reading: the graphs' history and AppKit's caches are full by then
P9_STEP=100    # updates between readings
P9_READINGS=10
P3_NOISE=0.4   # percentage points: the table notes a P3 worse than main only beyond this

# Budgets that may be pending, while the app lacks what they measure: none since ticket 10 (background mode and the
# hotkey). Any other pending budget fails the run, and so does one of these once it is measured.
ALLOWED_PENDING=()
BASELINE_REASON="the app renders no data yet (ticket 5): measured on an empty window, not judged"

log() { printf '%s\n' "$*" >&2; }
fail() { log "bench: $*"; exit 2; }

ids=()
for arg; do
    case $arg in
        --quick) fail "--quick is gone: every run is short now (docs/benchmarks.md)" ;;
        *) ids+=("$arg") ;;
    esac
done
wanted=" ${ids[*]:-${ALL[*]}} "
for id in $wanted; do [[ " ${ALL[*]} " == *" $id "* ]] || fail "unknown budget $id (known: ${ALL[*]})"; done
wants() { for id; do [[ $wanted == *" $id "* ]] && return 0; done; return 1; }

budget() { case $1 in P1) echo 0.1 ;; P2) echo 40 ;; P3) echo 2.5 ;; P4) echo 80 ;; P5) echo 5 ;; P6) echo 400 ;; P7) echo 100 ;; P9) echo 3 ;; P10) echo 10 ;; esac; }
unit() { case $1 in P1 | P3) echo % ;; P2 | P4 | P10) echo MiB ;; P9) echo objects ;; *) echo ms ;; esac; }

# record ID VALUE [EXTRA]: a measured result. VALUE is a number; EXTRA is a JSON object merged into the result
# (`{"baseline": true}` makes it a baseline).
record() {
    local extra=${3:-'{}'}
    $JQ -nc --arg id "$1" --argjson v "$2" --arg u "$(unit "$1")" --argjson b "$(budget "$1")" --argjson x "$extra" \
        '{id: $id, value: $v, unit: $u, budget: $b,
          pass: (if $x.baseline and $v < $b then null else $v < $b end)} + $x' >>"$RESULTS"
    log "$1: $2 $(unit "$1") (budget < $(budget "$1"))$($JQ -r 'if .baseline then ", baseline" else "" end' <<<"$extra")"
}
# missed ID REASON: the measurement ran and found no value (for example, the window never appeared).
missed() {
    $JQ -nc --arg id "$1" --arg u "$(unit "$1")" --argjson b "$(budget "$1")" --arg r "$2" \
        '{id: $id, value: null, unit: $u, budget: $b, pass: false, reason: $r}' >>"$RESULTS"
    log "$1: MISSED: $2"
}
# measure ID WHAT EXTRA COMMAND...: records the value COMMAND prints, or a miss if it prints none (the app
# exited, say).
measure() {
    local id=$1 what=$2 extra=$3 value
    shift 3
    if value=$("$@") && [[ -n $value ]]; then record "$id" "$value" "$extra"; else missed "$id" "$what gave no value"; fi
}
# pending ID REASON: not measurable yet.
pending() {
    $JQ -nc --arg id "$1" --arg r "$2" '{id: $id, reason: $r}' >>"$PENDING"
    log "$1: pending: $2"
}

# spread DECIMALS < NUMBERS: {"median": m, "min": n, "max": x, "runs": [in order]}.
spread() {
    $JQ -sc --argjson d "$1" 'def r: . * pow(10; $d) | round / pow(10; $d);
        (sort) as $s | ($s | length) as $n
        | {median: (if $n % 2 == 1 then $s[($n - 1) / 2] else ($s[$n / 2 - 1] + $s[$n / 2]) / 2 end | r),
           min: $s[0], max: $s[-1], runs: .}'
}
# stats < NUMBERS: {"median": m, "max": x}, to one decimal.
stats() {
    sort -n | awk '{ v[NR] = $1 } END {
        printf "{\"median\": %.1f, \"max\": %.1f}\n", NR % 2 ? v[(NR + 1) / 2] : (v[NR / 2] + v[NR / 2 + 1]) / 2, v[NR] }'
}

# top_cpu PID SECONDS: mean %CPU (100 % = one core) over SECONDS one-second samples of top, P1's method
# (SPEC.md §5). top's first two samples are dropped: the first covers no interval and the second under-reports.
top_cpu() {
    top -l $(($2 + 2)) -s 1 -pid "$1" -stats pid,cpu |
        awk -v pid="$1" '$1 == pid && ++n > 2 { sum += $2; k++ } END { if (!k) exit 1; printf "%.2f", sum / k }'
}
# cpu_percent PID SECONDS: the CPU time PID used over the next SECONDS, as a percentage of the time elapsed
# (100 % = one core): exact, where top's 1 s samples round and drift against the app's 1 s tick. After it, the work: the
# millions of instructions it ran a second, left out if they were not counted.
cpu_percent() {
    local a b  # "<cpu-ns> <clock-ns> <instructions>"
    a=$("$BENCH" cputime "$1") || return 1
    sleep "$2"
    b=$("$BENCH" cputime "$1") || return 1
    awk -v a="$a" -v b="$b" 'BEGIN { split(a, x, " "); split(b, y, " "); t = y[2] - x[2]
        printf "%.2f", (y[1] - x[1]) / t * 100
        if (y[3] > x[3]) printf " %.1f", (y[3] - x[3]) / t * 1000
        printf "\n" }'
}

# footprint_mib PID: the kernel's phys_footprint, what Activity Monitor's Memory column shows (A1).
footprint_mib() {
    footprint -f bytes --noCategories "$1" |
        awk '/phys_footprint:/ { printf "%.1f", $2 / 1048576; found = 1; exit } END { if (!found) exit 1 }'
}
# footprint_median: the median of 5 footprint_mib readings of the app, 2 s apart (logged).
footprint_median() {
    local i v readings=()
    for i in 1 2 3 4 5; do
        ((i == 1)) || sleep 2
        v=$(footprint_mib "$app_pid") || return 1
        readings+=("$v")
    done
    log "  footprint readings ${readings[*]} MiB"
    printf '%s\n' "${readings[@]}" | sort -n | sed -n 3p
}
# memory ID EXTRA: records the median of 5 footprint_mib readings of the app, 2 s apart, as the value, with their
# spread as min and max. Every reading is the same field, phys_footprint.
memory() {
    local id=$1 extra=$2 i v readings=() stats
    for i in 1 2 3 4 5; do
        ((i == 1)) || sleep 2
        v=$(footprint_mib "$app_pid") || { missed "$id" "footprint gave no value"; return 0; }
        readings+=("$v")
    done
    stats=$(printf '%s\n' "${readings[@]}" | sort -n |
        awk '{ v[NR] = $1 } END { printf "{\"median\": %.1f, \"min\": %.1f, \"max\": %.1f}\n", v[3], v[1], v[5] }')
    record "$id" "$($JQ .median <<<"$stats")" "$($JQ -c --argjson x "$extra" '{min, max} + $x' <<<"$stats")"
    log "$id: readings ${readings[*]} MiB"
}

# signpost LOG NAME AFTER TIMEOUT: prints the time of the first NAME signpost later than AFTER, waiting up to
# TIMEOUT seconds; fails if none comes.
signpost() {
    local deadline=$((SECONDS + $4)) t
    while ((SECONDS < deadline)); do
        t=$($JQ -r --arg n "$2" --argjson after "$3" 'select(.signpost == $n and .t > $after) | .t' "$1" \
            2>/dev/null | head -1 || true)
        [[ -n $t ]] && { echo "$t"; return 0; }
        sleep 0.05
    done
    return 1
}

app_pid=""
renders_data=""
# launch LOG [NAME=VALUE...]: opens the app in bench mode through Launch Services, as a user would, and waits for its
# first frame, and for its first data if it renders data. Sets app_pid and renders_data. With NAME=VALUE, more of bench
# mode's settings, it does not wait for data: the Performance page writes no `firstData`.
launch() {
    local setting settings=()
    for setting in "${@:2}"; do settings+=(--env "$setting"); done
    rm -f "$1"
    open -n --env TASKMAN_BENCH=1 ${settings[@]+"${settings[@]}"} --stdout "$1" "$APP"
    local shown=0 exe
    signpost "$1" firstFrame 0 30 >/dev/null || shown=$?
    app_pid=$($JQ -r 'select(.signpost == "launch") | .pid' "$1" 2>/dev/null || true)
    ((shown == 0)) || fail "the app showed no window within 30 s (log: $1)"
    [[ -n $app_pid ]] || fail "the app wrote no launch signpost (log: $1)"
    # top and footprint must measure this build's process, not another TaskMan.
    # ps shows the kernel's path, which has no symlinks in it; resolve ours the same way.
    exe=$(ps -p "$app_pid" -o comm=) || fail "the app exited right after its first frame (log: $1)"
    [[ $exe == "$(cd "$APP/Contents/MacOS" && pwd -P)/TaskMan" ]] || fail "pid $app_pid is $exe, not this build's TaskMan"
    renders_data=$($JQ -r 'select(.signpost == "launch") | .rendersData' "$1")
    if [[ $renders_data == true && $# -eq 1 ]]; then
        signpost "$1" firstData 0 30 >/dev/null || fail "the app rendered no data within 30 s (log: $1)"
    fi
}
# objects PID: how many objects the app holds in memory.
objects() { heap "$1" 2>/dev/null | awk '/^All zones:.*bytes\)/ { print $3; found = 1 } END { if (!found) exit 1 }'; }
# updated LOG N: waits until the app has made N updates; fails if it has not within 60 s.
updated() {
    local deadline=$((SECONDS + 60))
    until grep -q "\"n\":$2}" "$1"; do
        ((SECONDS < deadline)) || return 1
        sleep 0.1
    done
}
# trend < LINES of "x y": the median slope between any two of them, which one odd reading does not move.
trend() {
    awk '{ x[NR] = $1; y[NR] = $2
           for (i = 1; i < NR; i++) if ($1 > x[i]) print ($2 - y[i]) / ($1 - x[i]) }' | sort -g |
        awk '{ v[NR] = $1 } END { if (!NR) exit 1; printf "%.2f", NR % 2 ? v[(NR + 1) / 2] : (v[NR / 2] + v[NR / 2 + 1]) / 2 }'
}
# churn PID: starts and ends a process about 3 times a second while PID runs, so Details always has rows to insert and
# remove, whatever its order. Processes has the same list code, but its rows may keep still.
churn() { while kill -0 "$1" 2>/dev/null; do sleep 0.3; done; }
alive() { kill -0 "$1" 2>/dev/null; }
quit() {
    [[ -n $app_pid ]] || return 0
    # A signal ends the app before it can stop its `nettop`, which would run on into the next launch.
    pkill -KILL -P "$app_pid" -x nettop || true
    kill "$app_pid" 2>/dev/null || true
    for _ in {1..100}; do alive "$app_pid" || break; sleep 0.1; done
    if alive "$app_pid"; then kill -9 "$app_pid"; fi
    app_pid=""
}
trap quit EXIT

# The EXTRA for P3, P4 and P6: a baseline while the app renders no data.
judged() { if [[ $renders_data == true ]]; then echo '{}'; else $JQ -nc --arg r "$BASELINE_REASON" '{baseline: true, reason: $r}'; fi; }

mkdir -p "$OUT"
: >"$RESULTS"
: >"$PENDING"
machine=$(sysctl -n hw.model)
os=$(sw_vers -productVersion)
os_build=$(sw_vers -buildVersion)
xcode=$(xcodebuild -version 2>/dev/null | paste -sd ' ' - || echo unknown)
commit=$(git rev-parse --short HEAD)
tree=$(git rev-parse 'HEAD^{tree}')
if [[ -n $(git status --porcelain) ]]; then commit+="-dirty" tree=""; fi
log "bench: $machine, macOS $os ($os_build), $xcode, commit $commit, $mode run; budgets:$wanted"

# main_before: prints {ID: result} from the latest comparable result of main for each budget (see the top).
main_before() {
    local trees
    trees=$(git log --first-parent -n 500 --format=%T origin/main 2>/dev/null | $JQ -R . | $JQ -sc .)
    shopt -s nullglob
    local files=("$HISTORY"/*.json)
    shopt -u nullglob
    ((${#files[@]})) || { echo '{}'; return; }
    $JQ -sc --argjson trees "$trees" --arg mode "$mode" --arg machine "$machine" --arg ob "$os_build" \
        --arg xcode "$xcode" '
        map(select(.mode == $mode and .machine == $machine and .osBuild == $ob and .xcode == $xcode
                   and (.tree // "") != "")
            | . as $e | ($trees | index($e.tree)) as $i | select($i != null) | . + {pos: $i})
        | sort_by(.pos, -.time)
        | reduce .[] as $e ({};
            reduce $e.results[] as $r (.;
                if has($r.id) or $r.value == null then . else .[$r.id] = ($r + {commit: $e.commit}) end))' "${files[@]}"
}
git fetch -q origin main 2>/dev/null || log "bench: could not fetch origin/main; using the local copy"
before=$(main_before)

if wants P5 P7 P3 P1; then
    swift build -c release --product taskman-bench >"$OUT/swift-build.log" 2>&1 ||
        { tail -20 "$OUT/swift-build.log" >&2; fail "taskman-bench did not build"; }
fi
if wants P5; then
    line=$("$BENCH" --json | tail -1) || true  # exits 1 on a miss; the JSON says so
    $JQ -e 'has("id")' <<<"$line" >/dev/null 2>&1 || fail "taskman-bench printed no result"
    echo "$line" >>"$RESULTS"
fi

if wants P10 P6 P3 P4 P1 P2 P7 P9; then
    log "bench: building the Release app"
    make build CONFIGURATION=Release >"$OUT/xcodebuild.log" 2>&1 ||
        { tail -20 "$OUT/xcodebuild.log" >&2; fail "the app did not build"; }
fi

if wants P10; then
    rm -f "$OUT/TaskMan.zip"
    ditto -c -k --keepParent "$APP" "$OUT/TaskMan.zip"
    record P10 "$(stat -f %z "$OUT/TaskMan.zip" | awk '{ printf "%.2f", $1 / 1048576 }')"
fi

if wants P6 P3 P4 P1 P2 P7 P9 && pgrep -xq TaskMan; then
    fail "TaskMan is running; quit it first, so the measured instance is the only one"
fi
# On a locked screen no window becomes visible, so every launch would wait 30 s for a first frame and fail.
if wants P6 P3 P4 P1 P2 P7 P9 && grep -q '"CGSSessionScreenIsLocked"=Yes' <<<"$(ioreg -n Root -d1)"; then
    fail "the screen is locked; the app's window budgets need it unlocked (scripts/bench.sh P5 P10 runs without)"
fi

if wants P6; then
    log "bench: P6, 6 launches"
    rm -f "$OUT/p6-frame.txt" "$OUT/p6-data.txt"
    # since LOG NAME: ms from `launch` to signpost NAME.
    since() { $JQ -rs --arg n "$2" 'map({(.signpost): .t}) | add | (.[$n] - .launch) / 1e5 | round / 10' "$1"; }
    launch "$OUT/app-launch.jsonl"
    log "  warm-up launch (not counted): first frame $(since "$OUT/app-launch.jsonl" firstFrame) ms"
    quit
    for _ in 1 2 3 4 5; do
        sleep 1
        launch "$OUT/app-launch.jsonl"
        frame=$(since "$OUT/app-launch.jsonl" firstFrame)
        echo "$frame" >>"$OUT/p6-frame.txt"
        if [[ $renders_data == true ]]; then
            data=$(since "$OUT/app-launch.jsonl" firstData)
            echo "$data" >>"$OUT/p6-data.txt"
            log "  first frame $frame ms, first data $data ms"
        else
            log "  first frame $frame ms (no data rendered yet)"
        fi
        quit
    done
    frame=$(stats <"$OUT/p6-frame.txt")
    if [[ $renders_data == true ]]; then data=$(stats <"$OUT/p6-data.txt"); else data=null; fi
    judged=$(judged)
    ends=$($JQ -nc --argjson f "$frame" --argjson d "$data" '{firstFrame: $f, firstData: $d}')
    judged_end=$($JQ -c 'if .firstData then .firstData else .firstFrame end' <<<"$ends")
    record P6 "$($JQ -r .median <<<"$judged_end")" \
        "$($JQ -c --argjson e "$ends" --argjson j "$judged" --argjson s "$judged_end" -n '{max: $s.max} + $e + $j')"
    rm -f "$OUT/p6-frame.txt" "$OUT/p6-data.txt"
fi

if wants P3 P4 P1 P2 P7; then
    LOG=$OUT/app.jsonl
    # The first launch after a build is slower; P6 starts with an untimed one, and without P6 so does this.
    if ! wants P6; then
        launch "$LOG"
        quit
        sleep 1
    fi
    rm -f "$OUT/p3.txt" "$OUT/p3-work.txt" "$OUT/p4.txt"
    launches=1
    if wants P3 P4; then launches=$LAUNCHES; fi
    # A failed reading stops only its own budget; the launches go on for the other, with the same waits. Only the
    # app exiting stops them, and then both budgets still unmeasured are missed for that reason.
    p3_ok=true p4_ok=true p3_why="" p4_why=""
    n=0
    # Each launch: 10 s to settle, then P3's 60 s (or as long a wait), then P4's readings (or as long a wait), so
    # P4 and the background budgets see the same app history in a partial run as in a run of all budgets. The
    # last launch stays open for P1, P2 and P7.
    while :; do
        n=$((n + 1))
        launch "$LOG"
        sleep 10
        if wants P3 && $p3_ok; then
            if v=$(cpu_percent "$app_pid" "$P3_SECONDS"); then
                read -r v work <<<"$v"
                echo "$v" >>"$OUT/p3.txt"
                [[ -z $work ]] || echo "$work" >>"$OUT/p3-work.txt"
                log "  launch $n: P3 $v %, ${work:-uncounted} million instructions a second"
            else
                p3_ok=false p3_why="its CPU time could not be read in launch $n"
            fi
        elif wants P3 P4 P1 P2; then
            sleep "$P3_SECONDS"
        fi
        if alive "$app_pid" && wants P4 && $p4_ok; then
            if v=$(footprint_median); then
                echo "$v" >>"$OUT/p4.txt"
            else
                p4_ok=false p4_why="footprint gave no value in launch $n"
            fi
        elif wants P4 P1 P2; then
            sleep 8  # as long as P4's readings take
        fi
        if ! alive "$app_pid"; then
            if $p3_ok || [[ -z $p3_why ]]; then p3_ok=false p3_why="the app exited in launch $n"; fi
            if $p4_ok || [[ -z $p4_why ]]; then p4_ok=false p4_why="the app exited in launch $n"; fi
            break
        fi
        # Near the budget, one more batch of launches before judging.
        if wants P3 && $p3_ok && ((n == LAUNCHES && launches == LAUNCHES)); then
            median=$(spread 2 <"$OUT/p3.txt" | $JQ .median)
            if awk -v m="$median" -v b="$(budget P3)" -v near="$NEAR" \
                'BEGIN { d = m - b; if (d < 0) d = -d; exit !(d < near) }'; then
                launches=$((LAUNCHES + MORE))
                log "bench: P3 $median % is within $NEAR points of its budget: $MORE more launches"
            fi
        fi
        ((n < launches)) || break
        quit
        sleep 1
    done
    if wants P3; then
        if $p3_ok; then
            s=$(spread 2 <"$OUT/p3.txt")
            work='{}'
            if [[ -s $OUT/p3-work.txt ]]; then
                work=$(spread 1 <"$OUT/p3-work.txt" |
                    $JQ -c '{work: {value: .median, unit: "million instructions a second", min, max, runs}}')
            fi
            record P3 "$($JQ .median <<<"$s")" \
                "$($JQ -c --argjson j "$(judged)" --argjson w "$work" '{min, max, runs} + $w + $j' <<<"$s")"
        else
            missed P3 "$p3_why"
        fi
    fi
    if wants P4; then
        if $p4_ok; then
            s=$(spread 1 <"$OUT/p4.txt")
            record P4 "$($JQ .median <<<"$s")" "$($JQ -c --argjson j "$(judged)" '{min, max, runs} + $j' <<<"$s")"
        else
            missed P4 "$p4_why"
        fi
    fi
    rm -f "$OUT/p3.txt" "$OUT/p3-work.txt" "$OUT/p4.txt"

    if wants P1 P2 P7 && ! alive "$app_pid"; then
        app_pid=""
        for id in P1 P2 P7; do
            wants "$id" && missed "$id" "the app exited while its window was open"
        done
    elif wants P1 P2 P7; then
        kill -USR1 "$app_pid"  # bench mode closes the window
        sleep 2
        if ! alive "$app_pid"; then
            app_pid=""
            for id in P1 P2 P7; do
                wants "$id" && pending "$id" "the app quits when its window closes; background mode and the hotkey arrive in ticket 10"
            done
        else
            sleep 10
            # P2 likewise: P1_SECONDS + 10 s after the window closed.
            if wants P1; then
                log "bench: P1, $P1_SECONDS s with the window closed"
                measure P1 top '{}' top_cpu "$app_pid" "$P1_SECONDS"
            elif wants P2; then
                sleep "$P1_SECONDS"
            fi
            wants P2 && memory P2 '{}'
            if wants P7; then
                rm -f "$OUT/p7.txt"
                for _ in 1 2 3 4 5; do
                    if ! kill -USR1 "$app_pid" 2>/dev/null; then
                        missed P7 "the app exited"
                        break
                    fi
                    sleep 1
                    status=0
                    post=$("$BENCH" post-hotkey) || status=$?
                    if ((status == 2)); then
                        # The app supports the hotkey now (it outlived its window), so an unmeasured P7 is a miss.
                        missed P7 "posting the hotkey needs Accessibility permission for this terminal"
                        break
                    fi
                    ((status == 0)) || fail "post-hotkey failed"
                    hotkey=$($JQ -r .t <<<"$post")
                    if ! visible=$(signpost "$LOG" windowVisible "$hotkey" 5); then
                        missed P7 "the hotkey showed no window within 5 s"
                        break
                    fi
                    awk -v a="$hotkey" -v b="$visible" 'BEGIN { printf "%.1f\n", (b - a) / 1e6 }' |
                        tee -a "$OUT/p7.txt" | sed 's/^/  /' >&2
                done
                if [[ -s $OUT/p7.txt ]] && [[ $(wc -l <"$OUT/p7.txt") -eq 5 ]]; then
                    s=$(stats <"$OUT/p7.txt")
                    record P7 "$($JQ -r .median <<<"$s")" "$($JQ -c '{max}' <<<"$s")"
                fi
                rm -f "$OUT/p7.txt"
            fi
        fi
    fi
    quit
fi

if wants P9; then
    LOG=$OUT/app.jsonl
    log "bench: P9, ${#P9_PAGES[@]} pages, $((P9_FIRST + P9_STEP * (P9_READINGS - 1))) fast updates each"
    pages='{}' p9_why=""
    for page in "${P9_PAGES[@]}"; do
        rm -f "$OUT/p9.txt"
        launch "$LOG" TASKMAN_BENCH_INTERVAL_MS=$P9_INTERVAL_MS TASKMAN_BENCH_PAGE="$page"
        churn "$app_pid" &
        for ((i = 0; i < P9_READINGS; i++)); do
            n=$((P9_FIRST + i * P9_STEP))
            if ! updated "$LOG" "$n"; then p9_why="$page made no $n updates (is its window visible?)"; break 2; fi
            if ! v=$(objects "$app_pid"); then
                p9_why="heap gave no value on $page"
                alive "$app_pid" || p9_why="the app was closed or exited on $page"
                break 2
            fi
            echo "$n $v" >>"$OUT/p9.txt"
        done
        v=$(trend <"$OUT/p9.txt")
        log "  $page: $v objects an update ($(awk 'NR == 1 { a = $2 } END { print a, "to", $2 }' "$OUT/p9.txt"))"
        pages=$($JQ -c --arg p "$page" --argjson v "$v" '. + {($p): $v}' <<<"$pages")
        quit
        sleep 1
    done
    if [[ -z $p9_why ]]; then
        record P9 "$($JQ '[.[]] | max' <<<"$pages")" "$($JQ -c '{pages: .}' <<<"$pages")"
    else
        missed P9 "$p9_why"
    fi
    rm -f "$OUT/p9.txt"
    quit
fi

results=$($JQ -n --arg machine "$machine" --arg os "$os" --arg ob "$os_build" --arg xcode "$xcode" \
    --arg commit "$commit" --arg tree "$tree" --arg mode "$mode" --argjson time "$(date +%s)" \
    --slurpfile results "$RESULTS" --slurpfile pending "$PENDING" \
    'def byid: sort_by(.id | ltrimstr("P") | tonumber);
     {machine: $machine, os: $os, osBuild: $ob, xcode: $xcode, commit: $commit, tree: $tree, mode: $mode,
      time: $time, results: ($results | byid)}
     + (if ($pending | length) > 0 then {pending: ($pending | byid)} else {} end)')
mkdir -p "$HISTORY"
name=$commit
[[ -z $tree ]] && name+="-$(date +%Y%m%d-%H%M%S)"
# A run of some budgets adds to the commit's earlier results, by the same method on the same machine, macOS and
# Xcode, instead of replacing them: its budgets replace theirs, the others are kept.
if [[ -f $HISTORY/$name.json ]]; then
    results=$($JQ -n --argjson new "$results" --slurpfile old "$HISTORY/$name.json" '
        $old[0] as $o
        | if [$o.mode, $o.machine, $o.osBuild, $o.xcode, $o.tree]
             != [$new.mode, $new.machine, $new.osBuild, $new.xcode, $new.tree]
          then $new
          else ([$new.results[].id] + [$new.pending[]?.id]) as $ids
            | def byid: sort_by(.id | ltrimstr("P") | tonumber);
              def keep: map(select(.id as $i | $ids | index($i) | not));
              ((($o.results // []) | keep) + $new.results | byid) as $r
            | ((($o.pending // []) | keep) + ($new.pending // []) | byid) as $p
            | $new + {results: $r} + (if ($p | length) > 0 then {pending: $p} else {} end)
          end')
fi
echo "$results" >"$HISTORY/$name.json"
echo "$results" >bench.json
log "bench: wrote bench.json and bench/history/$name.json"

log ""
log "before: main ($($JQ -r '[.[].commit] | unique | join(", ") | if . == "" then "none" else . end' <<<"$before"), $mode run)    after: $commit"
# Neither note fails the run (rule 3, AGENTS.md). "worse than main": by more than 10 % of main's value and more than
# 1 % of the budget; for P3, by more than P3_NOISE points, the noise between launches. "% used": any budget above 75 %.
COMPARE='def ref: $before[.id] | if . == null or .baseline then null else .value end;
       def worse: ref != null and .value != null
           and (if .id == "P3" then .value - ref > '"$P3_NOISE"'
                else .value - ref > 0.10 * ref and .value - ref > 0.01 * .budget end);'
$JQ -r --argjson before "$before" "$COMPARE"'
      def crowded: .value != null and .value > 0.75 * .budget;
      (["ID", "before", "after", "max", "change", "limit", "result", "note"] | @tsv),
      (.results[] | [
          .id,
          ($before[.id].value // "—" | tostring) + (if $before[.id].baseline then " (baseline)" else "" end),
          (.value // "—" | tostring),
          (.max // "—" | tostring),
          (if (ref // 0) != 0 and .value != null
           then ((.value - ref) / ref * 100 | round + 0 | tostring) + " %" else "—" end),
          "< \(.budget) \(.unit)",
          (if .pass == null then "baseline" elif .pass then "pass" else "MISS" end),
          ([(if worse then "worse than main" else empty end),
            (if crowded then "\(.value / .budget * 100 | round) % used" else empty end)] | join(", ") | if . == "" then "—" else . end)
      ] | @tsv),
      (.pending[]? | [.id, "—", "—", "—", "—", "—", "pending", "—"] | @tsv)' bench.json | column -t -s $'\t' >&2

# For information: whether TaskMan does more work, which CPU % alone cannot say (docs/benchmarks.md).
$JQ -r --argjson before "$before" '
    .results[] | select(.work) | $before[.id].work.value as $ref
    | "work: \(.id) \(.work.value) \(.work.unit), main "
      + (if $ref then "\($ref) (change \((.work.value - $ref) / $ref * 100 | round + 0) %)" else "not counted yet" end)
    ' bench.json >&2

$JQ -r '
    .results[] | select(.value != null and .value > 0.75 * .budget)
    | "bench: warning: \(.id) uses \(.value / .budget * 100 | round) % of its budget (\(.value) of \(.budget) \(.unit))"
    ' bench.json >&2

status=0
$JQ -e 'all(.results[]; .pass != false)' bench.json >/dev/null || { log "bench: a budget was missed"; status=1; }
for id in $($JQ -r '.pending[]?.id' bench.json); do
    if [[ " ${ALLOWED_PENDING[*]-} " != *" $id "* ]]; then
        log "bench: $id is pending, and no budget may be pending once the app supports it (SPEC.md §8)"
        status=1
    fi
done
for id in $($JQ -r '.results[] | select(.value != null) | .id' bench.json); do
    if [[ " ${ALLOWED_PENDING[*]-} " == *" $id "* ]]; then
        log "bench: $id was measured, so remove it from ALLOWED_PENDING in scripts/bench.sh"
        status=1
    fi
done
((status == 0)) && log "bench: no budget missed"
exit $status
