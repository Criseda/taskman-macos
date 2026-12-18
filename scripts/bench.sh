#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
#
# scripts/bench.sh [ID...]   (`make bench` runs it with no IDs)
#
# Measures the budgets of SPEC.md §5 and writes bench.json (format in AGENTS.md). With no IDs it runs every
# automated budget, P1–P7 and P10, which takes about 8 minutes; P8 and P9 are manual (docs/checks.md).
# Exits non-zero if a budget is missed, or if a budget is pending that may not be (ALLOWED_PENDING below).
# If bench.json already exists it is kept as bench.previous.json and the before/after table compares the two:
# run it on main, then on the branch, for the before/after a PR needs (AGENTS.md rule 2).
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
# How each budget is measured (AGENTS.md "Benchmarks"); MiB are 2^20 bytes, as footprint and Activity
# Monitor count them:
#   P5   taskman-bench --json.
#   P10  the Release app zipped with ditto, as the release zip is made.
#   P6   5 launches through Launch Services, after one untimed launch: from signpost `launch` to `firstData`
#        (to `firstFrame` while the app renders no data); median, with the max alongside. Both ends are recorded.
#   P3   window open, 10 s after launch: mean of `top -l` 1 s samples over 5 minutes. top's first two samples
#        are dropped: the first covers no interval and the second under-reports (seen in SamplerTests, A2).
#   P4   window open, 310 s after launch (after P3, or a 5-minute wait without it): the median of 5 readings of
#        footprint's phys_footprint, 2 s apart, with their spread as min and max.
#   P1   window closed (SIGUSR1 in bench mode), after 10 s: as P3 over 60 s.  P2: as P4, 70 s after the window
#        closed (after P1, or a 60 s wait). Before either, the window stays open as long as in a full run.
#   P7   5 times: `taskman-bench post-hotkey` → signpost `windowVisible`, with the window closed before each;
#        median, with the max alongside.
# The single-quoted $names are jq variables, and `measure` calls top_cpu:
# shellcheck disable=SC2016,SC2329
set -euo pipefail
cd "$(dirname "$0")/.."

JQ=/usr/bin/jq  # ships with macOS
OUT=build/bench
APP=build/DerivedData/Build/Products/Release/TaskMan.app
BENCH=.build/release/taskman-bench
RESULTS=$OUT/results.jsonl
PENDING=$OUT/pending.jsonl
ALL=(P5 P10 P6 P3 P4 P1 P2 P7)

# Budgets that may be pending: the app quits when its window closes until ticket 10 adds background mode and
# the hotkey. Any other pending budget fails the run, and so does one of these once it is measured, so ticket 10
# must empty this list.
ALLOWED_PENDING=(P1 P2 P7)
BASELINE_REASON="the app renders no data yet (ticket 5): measured on an empty window, not judged"

log() { printf '%s\n' "$*" >&2; }
fail() { log "bench: $*"; exit 2; }

wanted=" ${*:-${ALL[*]}} "
for id in $wanted; do [[ " ${ALL[*]} " == *" $id "* ]] || fail "unknown budget $id (known: ${ALL[*]})"; done
wants() { for id; do [[ $wanted == *" $id "* ]] && return 0; done; return 1; }

budget() { case $1 in P1) echo 0.1 ;; P2) echo 30 ;; P3) echo 1.5 ;; P4) echo 80 ;; P5) echo 5 ;; P6) echo 300 ;; P7) echo 100 ;; P10) echo 10 ;; esac; }
unit() { case $1 in P1 | P3) echo % ;; P2 | P4 | P10) echo MiB ;; *) echo ms ;; esac; }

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

# stats < NUMBERS: {"median": m, "max": x}, to one decimal.
stats() {
    sort -n | awk '{ v[NR] = $1 } END {
        printf "{\"median\": %.1f, \"max\": %.1f}\n", NR % 2 ? v[(NR + 1) / 2] : (v[NR / 2] + v[NR / 2 + 1]) / 2, v[NR] }'
}

# top_cpu PID SECONDS: mean %CPU (100 % = one core) over SECONDS one-second samples.
top_cpu() {
    top -l $(($2 + 2)) -s 1 -pid "$1" -stats pid,cpu |
        awk -v pid="$1" '$1 == pid && ++n > 2 { sum += $2; k++ } END { if (!k) exit 1; printf "%.2f", sum / k }'
}

# footprint_mib PID: the kernel's phys_footprint, what Activity Monitor's Memory column shows (A1).
footprint_mib() {
    footprint -f bytes --noCategories "$1" |
        awk '/phys_footprint:/ { printf "%.1f", $2 / 1048576; found = 1; exit } END { if (!found) exit 1 }'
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
# launch LOG: opens the app in bench mode through Launch Services, as a user would, and waits for its first
# frame, and for its first data if it renders data. Sets app_pid and renders_data.
launch() {
    rm -f "$1"
    open -n --env TASKMAN_BENCH=1 --stdout "$1" "$APP"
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
    if [[ $renders_data == true ]]; then
        signpost "$1" firstData 0 30 >/dev/null || fail "the app rendered no data within 30 s (log: $1)"
    fi
}
alive() { kill -0 "$1" 2>/dev/null; }
quit() {
    [[ -n $app_pid ]] || return 0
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
commit=$(git rev-parse --short HEAD)
[[ -z $(git status --porcelain) ]] || commit+="-dirty"
log "bench: $machine, macOS $os, commit $commit; budgets:$wanted"

if wants P5 P7; then
    swift build -c release --product taskman-bench >"$OUT/swift-build.log" 2>&1 ||
        { tail -20 "$OUT/swift-build.log" >&2; fail "taskman-bench did not build"; }
fi
if wants P5; then
    line=$("$BENCH" --json | tail -1) || true  # exits 1 on a miss; the JSON says so
    $JQ -e 'has("id")' <<<"$line" >/dev/null 2>&1 || fail "taskman-bench printed no result"
    echo "$line" >>"$RESULTS"
fi

if wants P10 P6 P3 P4 P1 P2 P7; then
    log "bench: building the Release app"
    make build CONFIGURATION=Release >"$OUT/xcodebuild.log" 2>&1 ||
        { tail -20 "$OUT/xcodebuild.log" >&2; fail "the app did not build"; }
fi

if wants P10; then
    rm -f "$OUT/TaskMan.zip"
    ditto -c -k --keepParent "$APP" "$OUT/TaskMan.zip"
    record P10 "$(stat -f %z "$OUT/TaskMan.zip" | awk '{ printf "%.2f", $1 / 1048576 }')"
fi

if wants P6 P3 P4 P1 P2 P7 && pgrep -xq TaskMan; then
    fail "TaskMan is running; quit it first, so the measured instance is the only one"
fi
# On a locked screen no window becomes visible, so every launch would wait 30 s for a first frame and fail.
if wants P6 P3 P4 P1 P2 P7 && grep -q '"CGSSessionScreenIsLocked"=Yes' <<<"$(ioreg -n Root -d1)"; then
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
    launch "$LOG"
    sleep 10
    # P4 is read at the same point whether or not P3 runs: 310 s after the first frame. P1 and P2 need the
    # same time with the window open before it closes (P3, then P4's readings), so they measure the same app
    # history in a partial run as in a full one.
    if wants P3; then
        log "bench: P3, 5 minutes with the window open"
        measure P3 top "$(judged)" top_cpu "$app_pid" 300
    elif wants P4 P1 P2; then
        log "bench: 5 minutes with the window open (as during P3)"
        sleep 300
    fi
    if wants P4; then
        memory P4 "$(judged)"
    elif wants P1 P2; then
        sleep 8  # as long as P4's readings take
    fi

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
            # P2 likewise: 70 s after the window closed.
            if wants P1; then
                log "bench: P1, 60 s with the window closed"
                measure P1 top '{}' top_cpu "$app_pid" 60
            elif wants P2; then
                sleep 60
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

[[ -f bench.json ]] && mv bench.json bench.previous.json
$JQ -n --arg machine "$machine" --arg os "$os" --arg commit "$commit" \
    --slurpfile results "$RESULTS" --slurpfile pending "$PENDING" \
    'def byid: sort_by(.id | ltrimstr("P") | tonumber);
     {machine: $machine, os: $os, commit: $commit, results: ($results | byid)}
     + (if ($pending | length) > 0 then {pending: ($pending | byid)} else {} end)' >bench.json
log "bench: wrote bench.json"

log ""
prev=/dev/null before=none
if [[ -f bench.previous.json ]]; then prev=bench.previous.json; before=$($JQ -r .commit "$prev"); fi
log "before: $before    after: $commit"
# Rule 3 (AGENTS.md): a change blocks a PR only if it is worse by more than 10 % of the previous value and by
# more than 1 % of the budget. Separately, any budget above 75 % used is flagged, without failing the run.
$JQ -r --slurpfile prev "$prev" '
    (($prev[0].results // []) | map({(.id): .value}) | add // {}) as $before
    | def blocks: $before[.id] != null and .value != null and .value - $before[.id] > 0.10 * $before[.id]
          and .value - $before[.id] > 0.01 * .budget;
      def crowded: .value != null and .value > 0.75 * .budget;
      (["ID", "before", "after", "max", "change", "limit", "result", "note"] | @tsv),
      (.results[] | [
          .id,
          ($before[.id] // "—" | tostring),
          (.value // "—" | tostring),
          (.max // "—" | tostring),
          (if ($before[.id] // 0) != 0 and .value != null
           then ((.value - $before[.id]) / $before[.id] * 100 | round + 0 | tostring) + " %" else "—" end),
          "< \(.budget) \(.unit)",
          (if .pass == null then "baseline" elif .pass then "pass" else "MISS" end),
          ([(if blocks then "BLOCKS (rule 3)" else empty end),
            (if crowded then "\(.value / .budget * 100 | round) % used" else empty end)] | join(", ") | if . == "" then "—" else . end)
      ] | @tsv),
      (.pending[]? | [.id, "—", "—", "—", "—", "—", "pending", "—"] | @tsv)' bench.json | column -t -s $'\t' >&2

$JQ -r --slurpfile prev "$prev" '
    (($prev[0].results // []) | map({(.id): .value}) | add // {}) as $before
    | .results[] | select(.value != null)
    | (if $before[.id] != null and .value - $before[.id] > 0.10 * $before[.id]
          and .value - $before[.id] > 0.01 * .budget
       then "bench: \(.id) is worse than before by more than rule 3 allows (\($before[.id]) → \(.value) \(.unit)): a PR with this change is not mergeable"
       else empty end),
      (if .value > 0.75 * .budget
       then "bench: warning: \(.id) uses \(.value / .budget * 100 | round) % of its budget (\(.value) of \(.budget) \(.unit))"
       else empty end)' bench.json >&2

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
