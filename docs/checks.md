# Acceptance checks

Every criterion in SPEC.md §4 maps to an automated test (T) or a scripted manual check (M) here.
Filled in as features land (Phases 1–5).

| Spec item | Criterion | Kind | Test or script | Last result |
|---|---|---|---|---|
| §4.1, §4.2 | Other users' processes have no per-process numbers (shown as "—") | T | `ProcessSamplerTests` "gives other users' processes identity but no numbers" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.1 (D4) | Coalition totals readable without root | T | `CoalitionTests` "a root daemon's coalition can be read … without root" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.1 (D4) | Coalition memory matches `top` MEM (the counter Activity Monitor shows) for single-process root coalitions | T | `CoalitionTests` "coalition memory … matches top's MEM" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.1 (D4) | Coalition memory matches Activity Monitor | M | "Coalitions vs Activity Monitor" below | not run yet |

## Scripts

### Coalitions vs Activity Monitor (§4.1, decision D4)

Run as a normal user (not `sudo`) on the reference machine:

```sh
swift build -c release --product taskman-bench
.build/release/taskman-bench coalitions logd mds_stores opendirectoryd WindowServer
```

Open Activity Monitor → Memory tab, View → All Processes, and find the same PIDs.
For every row whose "Live processes in coalition" is 1, the Memory column must be within 1 MB + 3 % of "Coalition memory".
Rows with more than 1 live process are group totals and are expected to be higher (WindowServer: about 650 MB vs 655 MB in `top` on 2026-12-18).
Record the date, the macOS version and the four pairs of numbers below.

## Manual records

### P8 — scrolling 1,000 rows during live updates (Instruments, Hitches)

_Not run yet._

### P9 — 24-hour soak

_Not run yet._
