# Acceptance checks

Every criterion in SPEC.md §4 maps to an automated test (T) or a scripted manual check (M) here.
Filled in as features land (Phases 1–5).

| Spec item | Criterion | Kind | Test or script | Last result |
|---|---|---|---|---|
| §4.1, §4.2 | Other users' processes have no per-process numbers (shown as "—") | T | `ProcessSamplerTests` "gives other users' processes identity but no numbers" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.1 (D4) | Coalition totals readable without root | T | `CoalitionTests` "a root daemon's coalition can be read … without root" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.1 (D4) | Coalition memory matches `top` MEM (the counter Activity Monitor shows) for single-process root coalitions | T | `CoalitionTests` "coalition memory … matches top's MEM" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.1 | A single-process row of another user shows coalition totals only while its coalition holds exactly that process, re-checked every tick | T | `SnapshotTests` "coalition totals stand in for another user's process only while it is alone in its coalition" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.1 (D4) | Grouping uses the responsible pid, then the resource coalition, then the bundle path, in that order | T | `GroupingTests` "steps run in order: responsible pid, then coalition, then bundle path" (also: a terminal's root `login`, nested bundles, an app started from a terminal) | pass, 2026-12-18 |
| §4.1 | Helpers of Safari, Google Chrome, Visual Studio Code and Discord fold under their app | T | `GroupingTests` "fixtures: …" over `Tests/TaskManKitTests/Fixtures/*.json`, and "fixtures cover the apps SPEC 4.1 names" | pass, 2026-12-18 (fixtures recorded 2026-12-18 on macOS 27.3: Safari, Google Chrome, Code, Discord) |
| §4.1 | Processes without an app are grouped in "Background processes", macOS daemons in "macOS" | T | `GroupingTests` "processes without an app are grouped by coalition, in Background processes or macOS", "macOS locations" | pass, 2026-12-18 |
| §6 A1 | Memory of the current user's processes within 1 % of `footprint` (`phys_footprint`, Activity Monitor's Memory) | T | `SamplerTests` "A1: memory matches footprint within 1 %" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §6 A2 | CPU % of the current user's processes within ±2 points of `top` (a busy and an idle child process) | T (reference machine; skipped on CI runners) | `LoadTests` "A2: CPU % matches top within ±2 points" | pass 5 of 5, 2026-12-18, M3 Pro, macOS 27.3 |
| §5, architecture | Sampling stops when no one consumes snapshots | T | `SamplerTests` "… stops when the consumer leaves", "stops when the consumer's task is cancelled" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §6 A3 | Total CPU % within ±2 points of `top`'s "CPU usage" (user + sys), under steady load | T (reference machine; skipped on CI runners) | `LoadTests` "A3: total CPU % matches top within ±2 points" | pass 6 of 6, 2026-12-18, M3 Pro, macOS 27.3 |
| §6 A4, §4.3 | P/E core counts equal `hw.perflevel0/1.logicalcpu`; every core labelled P or E | T (reference machine; skipped on CI runners) | `SystemTests` "A4: P and E core counts match hw.perflevel*" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.3 | The labels sit on the right cores: background-QoS load lands on the cores labelled E | T (reference machine; skipped on CI runners) | `LoadTests` "cores labelled E are the ones background work runs on" (fails with the labels reversed) | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §6 A5 | Physical memory total equals `hw.memsize` | T | `SystemTests` "A5: total memory is exactly hw.memsize" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.3 | Memory breakdown (App, Wired, Compressed, Cached) agrees with `vm_stat`; pressure with `kern.memorystatus_vm_pressure_level` | T | `SystemTests` "memory breakdown agrees with vm_stat; pressure with sysctl" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.3 | Disk totals count physical disks: an uncached 32 MiB write shows up | T (reference machine; skipped on CI runners) | `SystemTests` "disk writes appear in the disk totals" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.3 | Network totals count physical interfaces only (no loopback, `utun`, bridges) and equal `netstat -b` | T | `SystemTests` "network counters: physical interfaces only, and the same numbers as netstat" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.2 | Other users' processes show "—" for CPU %, Memory, Threads and Disk; the tooltip text is "Needs admin helper (v1.1)" | T | `ProcessListTests` "other users' processes show — …" | pass, 2026-12-18 |
| §4.2 | Search filters by name, PID or bundle ID as you type | T | `ProcessListTests` "search filters by name, PID or bundle ID, ignoring case", "tree mode nests by parent pid; a search keeps the matches' ancestors" | pass, 2026-12-18 |
| §4.2 | Sorting by each column; tree rows nest by parent pid and collapse | T | `ProcessListTests` "sorting: …", "tree rows run depth first, …", "a process whose parent is gone is a root in tree mode" | pass, 2026-12-18 |
| §4.2 | Flat list and tree toggle; the eight columns, sortable; the "—" tooltip on screen; search as you type | M | "Details page" below | not run yet |
| §4.1 (D4) | Coalition memory matches Activity Monitor | M | "Coalitions vs Activity Monitor" below | not run yet |
| §4.3 | Memory numbers match Activity Monitor's Memory tab | M | "System numbers vs Activity Monitor" below | not run yet |
| §5 P2, P4 | The window keeps its size and position across launches, though it is not restorable (`AppDelegate`) | M | "Window frame" below | partly: a saved frame is restored at launch, 2026-12-18, M3 Pro, macOS 27.3; saving after a resize not run yet |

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

### System numbers vs Activity Monitor (§4.3)

On the reference machine:

```sh
swift build -c release --product taskman-bench
.build/release/taskman-bench system
```

Open Activity Monitor → Memory tab at the same time. Physical Memory must be equal. Memory Used, App Memory, Wired Memory, Compressed and Cached Files must each be within 0.1 GB (both sides move while you read them), and Memory Pressure must have the same colour (normal is green).
Then the CPU tab: with nothing heavy running, "CPU total" should be close to Activity Monitor's System + User.
Record the date, the macOS version and the pairs of numbers below.

### Window frame (§5 P2, P4)

The window is marked non-restorable, which keeps AppKit's focus-loss snapshot out of the app's memory. Its size and position must still come back:

1. `make run`, then move the window and resize it.
2. Quit with ⌘Q, then `make run` again: the window opens where it was, at the same size.
3. `defaults read io.github.criseda.taskman "NSWindow Frame main"` shows the new frame.

### Details page (§4.2)

Until ticket 6 adds the sidebar, this list is the window's only page, called the Processes tab.

`make run`, then:

1. The table lists every process, sorted by CPU %, highest first. Columns: Name, PID, User, CPU %, Memory, Threads, Disk read/s, Disk write/s. The numbers change every second; the selected row and the scroll position stay.
2. Click each column header: the rows sort by it; click again to reverse. Quit and relaunch: the sort and the column widths and order are kept.
   Right-click the header: the menu hides and shows each column except Name, and a hidden column stays hidden after a relaunch.
3. Rows of other users (root, `_windowserver`, …) show "—" in CPU %, Memory, Threads and both Disk columns. Hovering a "—" shows "Needs admin helper (v1.1)".
4. ⌘F focuses the search field. Typing "safari", a PID, or a bundle ID such as "com.apple.Safari" narrows the list with each key; clearing it brings every row back.
5. View → Show Processes as Tree (⌥⌘T): processes nest under their parents (`launchd` near the top), each parent with a disclosure button that collapses and expands it. A search in tree mode keeps each match's parents. The choice is kept after a relaunch.

## Manual records

### P8 — scrolling 1,000 rows during live updates (Instruments, Hitches)

Method: build the release app (`make build`) and open it, with the Details page (the Processes tab until ticket 6) sorted by CPU % so rows move every second. In Instruments, choose the Animation Hitches template and attach to the running TaskMan. Record for 30 s while scrolling the whole table up and down with the trackpad, fast and slow. Pass: no hitch is reported and no frame in the Frame Lifetimes track takes longer than 16 ms. Record the date, the macOS version, the number of rows and the longest frame.

_Not run yet._

### P9 — 24-hour soak

_Not run yet._
