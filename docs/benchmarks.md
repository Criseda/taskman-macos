# Benchmarks

How `scripts/bench.sh` measures each budget of SPEC.md §5, and the format of its result. When to run them is rule 2 of
AGENTS.md.

Besides `scripts/bench.sh` (AGENTS.md "Commands"):

- `swift run -c release taskman-bench --json` runs P5 alone;
- `make bench-1hz` shows P5 at the app's real rhythm of one pass a second, for information only: P3 budgets that cost.

## How each budget is measured

- **P5:** `taskman-bench` runs 200 sampler passes back to back after 20 warm-up passes (SPEC §5) and reports p50/p95 using signpost intervals.
  A pass reads every process and every coalition total. `make bench-1hz` runs passes once a second, for information only; P3 budgets that cost.
  Each timed pass is a signpost interval (`samplerPass`, category `bench`), visible in Instruments. `--json` prints the result as a `bench.json` result object.
  It also gives the work of a pass, in instructions (`ri_instructions` of `proc_pid_rusage`). The time depends on how busy the Mac is; the work hardly does: on 2026-12-28, with about 810 processes, four runs gave p95 2.07–3.15 ms and 14.62–14.72 million instructions. So compare the work with `main`'s to see whether a change makes the sampler do more. It grows with the number of processes: run both on the same day.
- **P1–P4:** `scripts/bench.sh` launches the release build through Launch Services (`open`) with `TASKMAN_BENCH=1` and waits 10 s. P3's CPU is the CPU time the app and the `nettop` it runs for the Network column used over 60 s divided by the time elapsed, read twice with `taskman-bench cputime <pid>` (`proc_pid_rusage`): exact, where `top`'s 1 s samples round and drift against the app's 1 s tick (12.61 % against `top`'s 12.46 % on one process over 20 s). The same readings give the work, in instructions a second, for information: it varies more than P5's, with what the Mac's processes do (six launches of 12 s on 2026-12-28: 46.2–51.2 million, and one of 68.5). P1 still averages `top -l 62 -s 1` with the first two samples dropped (SPEC §5).
  P3 and P4 come from 3 launches, after one untimed launch unless P6 ran: P3 over each launch's first 60 s, P4 right after as the median of 5 `phys_footprint` readings from `footprint <pid>`, 2 s apart; each budget's value is the median of the launches. Several launches, not a longer window: on 2026-12-19 a 60 s average moved by about 0.04–0.08 points within a run, against about 0.23 points between launches of one build, so one 5-minute launch was less certain than three 60 s ones. Memory was flat from 60 s to 300 s; growth is P9's.
  P1, P2 and P7 run in the last launch: P2 is read 70 s after the window closed, whether or not P1 runs.
  The app marks its window non-restorable (`AppDelegate`): otherwise AppKit snapshots the window whenever the app loses focus, and the freed 8.5 MiB buffer stays in the footprint, so P4 read about 20 or 29 MiB depending on whether anything took focus during the run.
  Then it sends SIGUSR1, on which the app in bench mode closes its window, and repeats for the background numbers (P1, P2). In bench mode the hotkey is on, whatever the saved choice, so the app stays.
  The script checks that the PID it measures is this build's TaskMan.
- **P6, P7:** with `TASKMAN_BENCH=1` the app writes signposts as JSON lines to stdout (`App/BenchMode.swift`), and the script collects them.
  P6 runs over 5 launches, after one untimed launch, from `launch` (the process's creation, from the kernel) to `firstData` (the first frame that shows a snapshot, committed and on screen): median, with the max alongside. `firstFrame` (the window's first frame) is recorded too.
  The app calls `BenchMode.dataRendered()` when the first snapshot is drawn, and `BenchMode.rendersData` is true; in bench mode the app stops if the call is made without the flag.
  If P6 misses, first try showing the window immediately and filling it from the first sampler pass, and other speed-ups that leave the design as it is; then report the numbers and propose a budget (the maintainer's instruction, and the design rule in AGENTS.md's workflow rule 4).
  For P7, `taskman-bench post-hotkey` posts the Ctrl+Shift+Esc key event from a separate process and prints the post time; the script reports the median of 5, with the max alongside. P7 runs from that post time to the app's `windowVisible` signpost, with both times on the same clock (`mach_continuous_time`, which signposts use).
  Posting key events needs Accessibility permission for Terminal, granted on the dev machine only. Without it P7 counts as missed, so `make bench` fails. TaskMan itself never needs or asks for Accessibility permission.
- **P8:** manual. Record results in `docs/checks.md`.
- **P9:** finds memory leaks in minutes. For each page that updates (Processes, Details, Performance), the script launches the app with bench mode's `TASKMAN_BENCH_INTERVAL_MS=30` and `TASKMAN_BENCH_PAGE`, waits for 300 updates, and then counts the objects the app holds (`heap <pid>`) every 100 updates, 10 times. The value is the median slope between any two readings, in objects per update, of the worst page. The windows look frantic meanwhile: leave them open and visible.
  The script starts and ends small processes all the while, so that rows come and go on Details. The two lists share their code, so Details stands for both when the rows of Processes keep still.
  It counts objects, not bytes: over 1,000 updates the count moves by about 300 on its own, while one buffer that grows moves the bytes by 700 KB. macOS's own caches give up to about 1 object per update.
  It does not see what the user's actions leave behind, nor what grows with time. For an action, repeat it 10 to 20 times through accessibility, four times over, and compare `heap <pid>` after each round: on 2026-12-28 every action was flat but opening a page (about 90 objects, 9 KB, in AppKit and SwiftUI) and changing between list and tree (about 110, 7 KB). To find where objects come from, launch with `open -n --env MallocStackLogging=1 …`, take `malloc_history <pid> -allByCount` twice, and compare the counts of each stack.
- Run benchmarks on the reference machine (SPEC §5) on mains power, with no other heavy apps open. CI checks correctness (tests, fixtures) and P10, which does not depend on the machine; the other budgets are too noisy on shared runners.

## CPU % depends on how busy the Mac is

**Read this before looking for the cause of a P3 or P6 that got worse.** CPU % is time on a core, not work done. On a quiet Mac, macOS runs light work on the efficiency cores and at low clock speeds to save power, so the same work takes longer and the percentage goes up. A busier Mac gives a better number.

Measured on 2026-12-28 (Mac15,6, macOS 27.3), with sampler passes once a second and no window (`taskman-bench 60 1000`), 7 s each, in turn:

| | CPU | Instructions a second | Ran on |
|---|--:|--:|---|
| Quiet | 1.12 %, 0.90 % | 15.5 million, 15.5 million | mostly efficiency cores, both kinds at 1.4–1.7 GHz |
| One core kept busy by another process | 0.28 %, 0.28 % | 16.2 million, 15.4 million | performance cores only, at 3.8 GHz |

The app with its window open, 12 s each: 2.57 % quiet, 1.93 % with a core busy, 2.52 % quiet again, at 49 million instructions a second each time.

That evening P3 missed its budget (2.5 % then) with 2.69 %, after 2.42 % in the afternoon. The afternoon's version, measured again in turn with the new one, was no better: 2.62 % against 2.58 % (3 launches of 20 s each). So:

- Never compare a CPU % or a launch time with a stored one to find a regression. Run both versions in turn, in one session.
- Do not keep a core busy to pass a budget: people mostly use TaskMan on a Mac that is not.
- Instructions (`ri_instructions` of `proc_pid_rusage`, `RUSAGE_INFO_V6`) say whether the app does more work, whatever the Mac is doing. `make bench` reports them as the work of P5 and P3. P5's is steady enough to show a small change, P3's only a large one. They do not say what that work costs the user.

## Comparison with other apps

`scripts/compare.sh` measures P1–P4 and P6 for TaskMan, Activity Monitor and TMOG for the README's table (SPEC §7), and writes `build/compare/results.json`. Run it before a release that updates the table; it takes about 20 minutes and opens windows throughout. `--short` tries the script in about 4 minutes, with numbers too rough to publish.

Every app is measured from outside, so its TaskMan numbers differ a little from `make bench`'s, which judges the budgets:

- **Settings:** each app shows its list of processes and updates every second, set through launch arguments, which change no saved setting. TaskMan is built under a bundle ID of its own, so it has a new user's columns. As installed, Activity Monitor updates every 5 seconds, and TMOG shows its Summary page and updates twice a second: the script measures both like that too, with one launch each.
- **CPU (P1, P3):** CPU time used over 60 s, as for P3, with the `nettop` TaskMan runs. Activity Monitor's data comes from `sysmond`, a daemon of macOS that works only when asked; its CPU time comes from `ps`, to 0.01 s, and is listed apart. P3 is the median of 3 launches, in turns; P1 is one window of 60 s, 10 s after the window closed. All three apps go on running then.
- **Memory (P2, P4):** the footprint, right after each CPU window; TaskMan's includes its `nettop`. `sysmond`'s is left out: only root may read it.
- **Launch (P6):** the median of 5 launches, after one that is not counted, from the creation of the process to the first picture of its window with the list in it (`taskman-bench film`). A picture is taken about every 25 ms, so a figure can be up to that much too high. TMOG's and Activity Monitor's first rows still lack CPU figures; TaskMan's have them.

On 2026-12-28 (Mac15,6, macOS 27.3, commit 7803fff, Activity Monitor 10.14, TMOG 1.1.0, about 800 processes):

| | TaskMan | Activity Monitor | `sysmond` for it | TMOG | Activity Monitor as installed | `sysmond` for it | TMOG as installed |
|---|---|---|---|---|---|---|---|
| P1 | 0.01 % | 2.88 % | 3.98 % | 13.60 % | 1.46 % | 0.95 % | 19.91 % |
| P2 | 33.7 MiB | 86.3 MiB | — | 100.6 MiB | 85.7 MiB | — | 272.9 MiB |
| P3 | 2.60 % (2.34–2.77) | 5.04 % (5.02–5.19) | 3.99 % | 8.89 % (8.55–8.96) | 2.03 % | 0.98 % | 34.81 % |
| P4 | 35.9 MiB | 191.0 MiB | — | 91.0 MiB | 84.0 MiB | — | 256.5 MiB |
| P6 | 404 ms | 596 ms | — | 975 ms | — | — | — |

`make bench` read P3 2.48 % (2.42 % two hours later) and P6 331 ms on the same day.

## The result: `bench.json`

`bench.json` format (keep it stable, CI and humans read it). `machine` is filled in automatically from `sysctl hw.model`:

```json
{ "machine": "Mac15,6", "os": "26.x", "osBuild": "25A354", "xcode": "Xcode 26.0 Build version 17A324",
  "commit": "abc123", "tree": "<tree hash>", "mode": "launches", "time": 1766100000,
  "results": [ { "id": "P5", "value": 3.1, "unit": "ms", "budget": 5.0, "pass": true },
               { "id": "P7", "value": 42.0, "unit": "ms", "budget": 100, "pass": true, "max": 51.3 } ],
  "pending": [ { "id": "P1", "reason": "…" } ] }
```

- `commit` ends in `-dirty` when the tree has uncommitted changes; `tree` is then empty. Memory and zip sizes are in MiB (2^20 bytes), labelled `MiB`.
- `mode` names the measurement method, `launches` since 2026-12-19; history compares only results of the same method (the earlier `full` and `quick` runs averaged `top` over 5 minutes and 60 s). Each run is also kept as `bench/history/<commit>.json` (gitignored); a run of some budgets adds to the commit's file.
- P6 and P7 give the median as `value` and the slowest of the 5 runs as `max`. P6 also records both of its possible ends, `firstFrame` and `firstData`, each as `{median, max}`; `firstData` is null while the app renders no data.
- P3 and P4 give the median of their launches as `value`, with `min`, `max` and `runs` (each launch's value, in order). P2 gives the median of 5 `phys_footprint` readings, 2 s apart, with their spread as `min` and `max`.
- P5 and P3 also have `work`: `{value, unit}` in millions of instructions, a pass for P5 and a second for P3, there with `min`, `max` and `runs`. It has no budget and never fails a run; the bench prints it under the table, next to `main`'s. It is left out where the kernel counts no instructions.
- `"pass": null` with `"baseline": true` and a `reason`: P3, P4 and P6 of a build that renders no data (`BenchMode.rendersData` is false). Recorded, not judged; a baseline over its budget is still a miss. The app renders data, so all three are judged.
- `pending` lists budgets the app cannot be measured on yet, with the reason, and is left out when empty. Only the budgets in `ALLOWED_PENDING` (`scripts/bench.sh`; empty since ticket 10) may be pending. Any other pending budget fails the run, and so does a listed budget that gets measured. SPEC §8: v1 cannot ship with any budget pending.

A measurement that ran but found no value (for example, no window appeared) is a result with `"value": null, "pass": false` and a `reason`.
