# AGENTS.md — How to work on TaskMan

Read `SPEC.md` first. It defines what v1 is, the performance and accuracy budgets, and what "done" means.
This file tells you **how** to build it. `docs/spikes.md` records the Phase 0 measurements and the maintainer's decisions (D1–D4) behind several rules below.

---

## Repository layout

```
taskman-macos/
├── SPEC.md                     # what to build, budgets (changed only with the maintainer's approval)
├── AGENTS.md                   # this file
├── Makefile                    # build / test / bench / release entry points
├── Package.swift               # Swift package at the root: TaskManKit, taskman-bench, tests
├── TaskMan.xcodeproj           # the app target; links TaskManKit from the root package
│                               # App/ is a folder-synchronised group: new files need no project edit
├── Info.plist                  # only the keys Xcode cannot generate: LSEnvironment (space-saving malloc, budget P2)
├── App/                        # the macOS app target (UI only)
│   ├── main.swift              # entry point: a plain AppKit application
│   ├── AppDelegate.swift       # window control, hotkey handling, activation policy
│   ├── MainWindow.swift        # the window: NSSplitViewController sidebar, toolbar with the search
│   ├── MainSplitViewController.swift  # the sidebar with names, as icons, or hidden
│   ├── AppIcon.icon            # the app icon, an Icon Composer document: macOS draws its dark and tinted versions
│   ├── MainMenu.swift          # the menu bar, built in AppKit after the first frame
│   ├── EndTasks.swift          # End task, Restart, End Process Tree, Force end: the sheet, the notice, the keys
│   ├── RunTask.swift           # Run New Task: the sheet that opens an app, file or folder
│   ├── BenchMode.swift         # TASKMAN_BENCH=1: signposts for scripts/bench.sh
│   ├── Model/                  # LiveModel (snapshots, running apps) and WindowModel (page, search)
│   ├── Views/                  # SwiftUI views: the sidebar and the pages (MainView), Settings among them
│   ├── Tables/                 # the one table both lists use (TaskOutline) and each page's part of it
│   ├── Graphs/                 # the Performance page's graphs: Core Animation lines, colours, scales
│   ├── Hotkey/                 # the Carbon hotkey, BackgroundMode, the menu-bar item, Open at login
│   └── Updates/                # (ticket 11) Sparkle integration + Homebrew detection
├── Sources/
│   ├── TaskManKit/             # all system data, no UI
│   │   ├── Sampler/            # the sampling actor and snapshot types
│   │   ├── Processes/          # libproc reading, resource-coalition totals
│   │   ├── System/             # CPU cores, memory, disk, network totals
│   │   ├── Grouping/           # process → app grouping
│   │   ├── Startup/            # (ticket 9) launchd plist listing
│   │   ├── Control/            # ending tasks: what a row covers, the same-process check, signals; what Run New Task opens
│   │   ├── Util/               # RowTree (rows as a tree, table updates), time conversion, BenchClock, BackgroundLookup, RingBuffer, HotkeySetting
│   │   └── PrivateAPI.swift    # the ONLY place private symbols are declared
│   └── taskman-bench/          # CLI: sampler cost (P5, `--json`), coalition totals, the P7 hotkey poster
├── Tests/TaskManKitTests/      # unit tests + Fixtures/ (process-tree JSON)
├── scripts/
│   ├── bench.sh                # runs every automated budget (P1–P7, P10), writes bench.json
│   ├── ci-test.sh              # CI's `make test`: prints the threads of a test run that hangs
│   └── release.sh              # archive, ad-hoc sign, zip, notes (the appcast comes with ticket 11)
├── spikes/                     # Phase 0 experiments; not built or shipped
└── docs/
    ├── checks.md               # manual checks and their latest results
    └── spikes.md               # Phase 0 findings and maintainer decisions
```

## Commands

| Task | Command | Status |
|---|---|---|
| Build the app | `make build` (`xcodebuild -project TaskMan.xcodeproj -scheme TaskMan -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData build`); `CONFIGURATION=Debug` for a debug build | works |
| Build and open the app | `make run` | works |
| Core unit tests | `make test` (`swift test`) | works |
| Sampler benchmark (P5) | `swift run -c release taskman-bench --json` | works |
| P5 at the app's 1 s rhythm (information only; P3 budgets this cost) | `make bench-1hz` | works |
| All budgets | `make bench` (`scripts/bench.sh`, about 6 minutes, before each release) → writes `bench.json` and `bench/history/<commit>.json`, exits non-zero on any miss; `scripts/bench.sh P6 P3 P4` runs only the budgets named | works |
| Lint | `make lint` (`swift format lint --strict --recursive App Sources Tests Package.swift`, settings in `.swift-format`: 4-space indent, 120 columns); `make format` fixes most findings | works |
| Release build | `make release VERSION=x.y.z` (`scripts/release.sh`) → `dist/`: the zip, its debug symbols and the notes; publishes nothing | works |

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
- `"pass": null` with `"baseline": true` and a `reason`: P3, P4 and P6 of a build that renders no data (`BenchMode.rendersData` is false). Recorded, not judged; a baseline over its budget is still a miss. The app renders data, so all three are judged.
- `pending` lists budgets the app cannot be measured on yet, with the reason, and is left out when empty. Only the budgets in `ALLOWED_PENDING` (`scripts/bench.sh`; empty since ticket 10) may be pending. Any other pending budget fails the run, and so does a listed budget that gets measured. SPEC §8: v1 cannot ship with any budget pending.

A measurement that ran but found no value (for example, no window appeared) is a result with `"value": null, "pass": false` and a `reason`.

## Workflow rules

1. **One ticket per PR.** Keep changes inside the ticket's area. Don't refactor unrelated code.
2. Before opening a PR run `make lint test`. **Benchmarks run once per release, not per PR** (the maintainer's decision, 2026-12-22: they took more time than the work):
   - an ordinary PR needs none on the maintainer's Mac; CI runs the tests and checks P10;
   - a PR that changes how TaskMan reads system data (the sampler and what it calls in `TaskManKit`) also runs `scripts/bench.sh P5`, which takes seconds and opens no window; say the result in the PR;
   - before each release, run all budgets (`make bench`, about 6 minutes) once, on the commit to release, at a time when the maintainer does not need the Mac. Those are the numbers the README table uses.

   Run more only when the maintainer asks, or to find which change caused a miss.
3. A budget that is missed blocks the PR or the release, even if the feature works. Getting worse within a budget blocks nothing: say so in the PR or the release's report.
   The bench's table compares with the latest result of `main` in `bench/history/` (same method, machine, macOS and Xcode), usually the last release's, notes what is `worse than main`, and warns about any budget above 75 % used. When a release misses a budget, look for the cause among the changes since that result.
   When P3's median lands within 0.2 points of its budget, the bench runs 3 more launches and judges the median of all 6: launches of one build spread by about 0.23 points.
4. Never change budgets or acceptance criteria without the maintainer's explicit approval, item by item, backed by measured numbers. If one seems wrong, say so in the PR and stop.
   **Design comes before budgets (the maintainer's rule, 2026-12-20).** TaskMan must look and behave like a native Apple app, with Windows Task Manager's muscle memory. Never meet a budget by changing how the app looks, behaves or works with accessibility: no hand-drawn substitutes for standard window parts, no smaller default window, no controls that VoiceOver cannot read. Make it fast in ways the user cannot see (defer work until after the first frame, cheaper code that looks the same). If a budget still misses, report the measured numbers and propose the budget change.
5. Every new source file starts with `// SPDX-License-Identifier: GPL-3.0-only` (`#` in shell scripts, Makefiles and YAML). Files that require a specific first line (`Package.swift`'s `swift-tools-version`, a script's shebang) put it on line 2.
6. No new dependencies except Sparkle 2. Ask first for anything else.
7. No telemetry, no network calls except the Sparkle appcast and its downloads.
8. Update `docs/checks.md` when you change something covered by a manual (M) check.
9. The README's pictures show sample data, never what runs on the maintainer's Mac (the maintainer's decision, 2026-12-22). Make
   them with a temporary build that is never committed, in light and dark.

On GitHub, the "Protect main" ruleset enforces rule 1: every change reaches `main` through a pull request that passes the `test-and-build` CI job. Merges are squash or rebase only, history stays linear, and `main` cannot be force-pushed or deleted.
Name branches `ticket-<n>-<short-name>` (for example `ticket-1-scaffold`) and add user-visible changes to `CHANGELOG.md` under "Unreleased".

## Releasing

Only when the maintainer says so: a release is public, and the tag starts it.

One Xcode is used everywhere, 27.3 now: on the maintainer's Mac and, as `DEVELOPER_DIR`, in `ci.yml` and
`release.yml`. After an Xcode update, change both files. Only CI's `test-macos-26` job differs: it runs the tests on the
oldest macOS TaskMan supports, whose runners have no Xcode 27.

1. Run all budgets (rule 2) on the commit to release.
2. In a pull request: set `MARKETING_VERSION` in the Xcode project (Debug and Release; the build number follows it)
   and move CHANGELOG's "Unreleased" entries under `## X.Y.Z`, which becomes the release notes. Try it with
   `make release VERSION=X.Y.Z`.
3. Once merged, tag that commit on `main` `vX.Y.Z` and push the tag. The Release workflow tests, packages and
   publishes the GitHub release; it refuses a tag that is not on `main` or does not match step 2.
   Published releases are immutable (a repository setting): the zip and its tag cannot be replaced, so a mistake
   needs a new version.
4. The cask is `Casks/taskman.rb` in `Criseda/homebrew-tap`. The tap's daily Bump workflow (or a run by hand from its
   Actions tab) opens the pull request with the new version and SHA-256. The first release's cask is added by hand,
   after the release exists: the tap's CI downloads what the cask points at. Do not mark the GitHub release as a
   pre-release, or Bump will not see it.

The release app is archived (`xcodebuild archive`), not built: a plain build carries the `get-task-allow` entitlement,
which lets other processes attach to TaskMan. The benches measure the plain build: the same code, with its symbols.

## Architecture rules

- **No system calls on the main thread.** All sampling happens in `actor Sampler`.
  What a table needs beyond the snapshot is looked up in the background and drawn when it arrives: icons (`ProcessIcons`), user names and bundle IDs (`BackgroundLookup`). On the main thread use `UserNames.known`; `UserNames.name` waits for the answer.
- The sampler produces **one immutable `Snapshot` per tick** (default 1 s). The UI observes a single `@Observable` model that swaps in the new snapshot once per tick. No per-row publishers.
- Every snapshot the UI gets **has rates**, so CPU and disk never appear after memory: a stream starts with a baseline pass that is not shown, and its first snapshot follows 150 ms later (`Sampler.warmUp`). Before the first frame at launch, this costs P6 nothing.
- The sampler **stops completely** when no window is visible. Nothing runs on a timer in the background.
- `Sampler` reads the time and sleeps only through its `SamplerClock`: `MachClock` in the app, `ManualClock` in tests.
- History lives in a fixed-capacity `RingBuffer` (`PerformanceHistory`: 60 s at High, 155 points). Nothing grows without bound. `LiveModel` adds to it on every page, so the graphs are full when Performance opens; time without sampling is a gap in the line.
- Both process lists are one `NSOutlineView` implementation (`App/Tables/TaskOutline.swift`): reload only changed rows (`RowTree`), preserve selection and scroll position.
  `ProcessTable` (Details) and `GroupTable` (Processes) subclass its coordinator with their rows, cells and menus only. Put anything a table does in `TaskOutlineCoordinator`, so both pages get it.
  What to move, insert and reload is worked out in `RowTree` and `RowMoves` (`TaskManKit/Util`, tested); the tables only apply it.
- Graphs are Core Animation layers (`GraphLines`), redrawn once per sample: they step, as Windows' and Activity Monitor's do. Smooth scrolling was built and looked odd to the maintainer (2026-12-22): do not bring it back.
  Not a `Canvas`: with the page's graphs in canvases the app's footprint was 146 MB, against 29 MB with layers, at the same 3.6 % CPU (2026-12-22, one 20 s run each).
- `TaskManKit` must not import SwiftUI or AppKit (Foundation, Darwin and IOKit only), so it stays testable and benchmarkable on its own.
- Ending a task never blocks the UI. Show errors inline.
- **App shell (decision D3, revised by the maintainer on 2026-12-20):** a plain AppKit application (`main.swift`) whose `AppDelegate` owns the window, the menus, the hotkey and the activation policy. SwiftUI draws the sidebar and the pages, hosted in the window; tables are `NSOutlineView` through `NSViewRepresentable`.
  The window is built as Apple's own apps build theirs (Notes, Finder): an `NSSplitViewController` with a sidebar item (the system's sidebar material; its button and ⌃⌘S shrink it to icons, as in Windows 11, see below) and a unified `NSToolbar` with the standard `NSSearchToolbarItem` in the middle. A hand-drawn title bar hid its own controls under the system's title-bar views, and SwiftUI's `NavigationSplitView` with `.searchable` cost about 25 ms more at launch than this.
  `MainSplitViewController` shows the sidebar with names, as icons, or not at all, as `SidebarLayout` (TaskManKit) decides: the button never hides it in a window with room for the icons (the maintainer's decision, 2026-12-22). It is one `List` at two widths, 56 points and the user's; `CADisplayLink` moves the edge, because AppKit animates a sidebar only when it hides. Two other builds were rejected by the maintainer (2026-12-22): a narrow full-height sidebar, whose edge ran beside the green button and pushed the sidebar button into the toolbar's overflow menu, and a separate strip of icons in the page, which showed both sidebars at once while one slid away.
  So the window has no full-size content: the sidebar starts below the title bar, and the sidebar button is a navigational toolbar item, beside the window's buttons. Film such a change (capture the window every 20 ms), do not only compare the two ends.
  The menu bar is built in AppKit (`MainMenu`) once the window's first frame is on screen: SwiftUI's `Commands` built it before the window, about 20 ms. The default window is 960×640.
  Measured on 2026-12-20 (P6, `scripts/bench.sh`): 317 ms with the grouped Processes page, against 294 ms for ticket 5's window. In an earlier build of this shell, the toolbar cost about 20 ms and the standard search item about 25 ms; a plain search field saved 12 ms but did not look or shrink like Apple's, and the maintainer chose the standard one.
  Put commands for a page (ticket 8's End task) in the page's header row or the toolbar, as Apple's apps do.
- **Other users' processes (decision D1):** they get identity (name, PID, user, path, coalition) but no per-process numbers. The Details page shows "—" (SPEC 4.2).
  Coalition totals appear only on Processes-page rows where SPEC 4.1 allows them. Each tick, check that a single-process row's coalition still has exactly that one process.

## System API notes (read before touching `TaskManKit`)

- **Process list:** `proc_listallpids`, then `proc_pidinfo(PROC_PIDT_SHORTBSDINFO)` for uid, ppid and name, which works for every pid.
  For the current user's processes, add `proc_pid_rusage(RUSAGE_INFO_V2)`, which has every field TaskMan uses (`ProcessSamplerTests` fails if one goes missing or differs from V6): from V4 on, the kernel also reads instruction and cycle counters (5.5 ms instead of 3.4 ms for 620 processes, at one pass a second).
  Count threads with `PROC_PIDLISTTHREADS` (1.7 ms), not `PROC_PIDTASKINFO` (2.8 ms, which adds up every thread's times), and only while the Threads column is shown.
  Static data (user, parent, name, path, coalition, responsible pid) is cached by pid, checked against the start time from `proc_pid_rusage`, and re-read a tenth at a time each pass (`ProcessSampler`).
  For **every** process of another user (about 35 %: root, `_windowserver`, …), all of these except `SHORTBSDINFO` and `proc_pidpath` fail with `EPERM` (docs/spikes.md §1). Show what's available, never crash.
- **Command lines:** `sysctl(KERN_PROCARGS2)` gives them for the current user's processes only (479 of 479; all 309 of other users failed with `EINVAL`; 2026-12-23, macOS 27.3). One pass over the 479 takes about 2.6 ms, half of P5's budget, so read each once and keep it, not on every pass; `exec` changes it but keeps the start time.
  The buffer holds the argument count, the executable's path, the arguments and then the environment: stop after the count, because the environment often holds secrets.
- **CPU time units:** on Apple Silicon, `ri_user_time` and `ri_system_time` are in **Mach absolute time ticks**, not nanoseconds. Convert with `mach_timebase_info`; on M-series it is 125/3 (`Util/MachTime.swift`). Getting this wrong makes CPU % roughly 40× too low.
- **Per-process memory:** use `ri_phys_footprint`. That's what Activity Monitor's Memory column shows (A1).
- **Resource coalitions:** `proc_pidinfo(pid, 20 /* PROC_PIDCOALITIONINFO */)` gives any pid's coalition id without privileges. `coalition_info_resource_usage` gives that coalition's totals.
  The struct is undocumented. Word offsets: 3 = CPU (Mach ticks), 6 = bytes read, 7 = bytes written, 40 = current footprint.
  `CoalitionReader` checks the layout at startup and turns coalition totals off if the check fails. CPU and disk include tasks that have exited, and CPU trails live tasks by a few ms.
- **Private symbols:** declared only in `PrivateAPI.swift`, resolved at run time with `dlsym(RTLD_DEFAULT, …)` and cast to `@convention(c)` function types. Never use `@_silgen_name`.
  A symbol missing from a future macOS must disable only the feature that depends on it, never the app or the rest of the sampler.
  `PrivateAPITests` checks that every symbol resolves on the reference machine; add each new symbol to `PrivateAPI.allSymbols`.
- **Per-core load:** `host_processor_info(PROCESSOR_CPU_LOAD_INFO)`; compute deltas between ticks. Remember to `vm_deallocate` the returned array. The tick counters are 32-bit and wrap: subtract with `&-`.
  Total CPU % is busy (user + system + nice) ticks over all ticks across all cores, 0–100, as `top`'s "CPU usage" line (A3).
- **Core types:** `CPU.info()` reads names, counts and caches from `sysctl hw.perflevelN.*`, `hw.nperflevels` levels, fastest first. M1 to M4 have "Performance" and "Efficiency", M5 "Super" and "Efficiency", M5 Pro and Max "Super" and "Performance", M6 all three. Never assume that level 0 is P and level 1 is E, and never keep a list of chips: a type with an unknown name is not shown.
  The IORegistry `IODeviceTree:/cpus` nodes carry `cluster-type` (`E`; `P`, the fastest type, so super on M5 and later; `M`, the performance cores beside super ones) and `logical-cpu-id`. On the M3 Pro, cpu0–5 are E and cpu6–10 are P.
  `logical-cpu-id` is the `host_processor_info` index: background-QoS load, which runs only on E cores, lands on indexes 0–5 (`LoadTests`). If the registry disagrees with `hw.perflevel*`, cores are shown unlabelled, never mislabelled.
- **Clock speeds:** `ClockReader` takes the time each core spent at each speed from `libIOReport` (private, no privileges; `PrivateAPI.IOReport`) and the speeds from the power manager's `voltage-states…-sram` tables in the I/O Registry: hertz on M1 to M3, kilohertz later. About 1 ms a pass, so only while the Performance page is shown (`SamplingNeeds.devices`).
  A core type whose number of speeds differs from its table's shows no speed. The speed is the one macOS asks for: a chip slowing down against heat may run below it (macmon issue 78). Checked on an M3 Pro only; the M4 to M6 layouts come from macmon's source.
  The system level cache (what other makers call L3) is not reported by macOS and published sizes disagree, so it is not shown.
- **Memory breakdown and pressure:** `host_statistics64(HOST_VM_INFO64)` and `sysctl kern.memorystatus_vm_pressure_level` (1 normal, 2 warning, 4 critical). Pages are `host_page_size` (16 KiB).
  As Activity Monitor splits it: App = internal − purgeable pages, Wired = wired, Compressed = compressor pages, Cached = external + purgeable; Used = App + Wired + Compressed; total = `hw.memsize` (A5).
- **Disk totals:** IOKit `IOBlockStorageDriver` → `Statistics` (bytes read/written); compute deltas per driver, counting only drivers present in both ticks.
  Leave out disk images (their block storage device's `Physical Interconnect` is `Virtual Interface`): their I/O also reaches the disk holding the image file.
  `Total Time (Read)` and `(Write)` add up overlapping operations (7 s in one second at 8 reads at once): good for the time one operation takes, useless as "active time".
- **Disk names:** `DiskInfoReader` reads model, type and size from the driver's parent and child in the I/O Registry, and volumes from `getfsstat(MNT_NOWAIT)`, which cannot hang on a disk that does not answer. The volumes of one APFS container share their free space.
- **Network totals:** physical interfaces are those with an `IONetworkInterface` in the I/O Registry; that leaves out loopback, `utun` (VPN traffic also crosses Wi-Fi), bridges and AWDL.
  Read names and counters with `sysctl(IFMIB_IFDATA)` per interface index up to `IFMIB_IFCOUNT` (what `netstat -b` shows). Not `NET_RT_IFLIST2`: its counters wrap at 32 bits on macOS 27.3, like `getifaddrs`'s, and it costs about 80 µs a call.
- **App grouping (SPEC 4.1, decision D4):** in order:
  1. Responsible PID, from `responsibility_get_pid_responsible_for_pid`; current user's processes only.
  2. Resource coalition, which also catches root-owned helpers such as a terminal's `login`.
  3. Executable path inside a `.app` bundle.

  Don't walk parent PIDs: XPC services are children of launchd, so the parent chain found 0 of Safari's 16 helpers.
  Map to apps with `NSWorkspace.shared.runningApplications`; do the AppKit part in the app target and pass the mapping into Kit.
  Read that list on the main thread only, whatever its header says: a background read while an app starts or quits crashes (reproduced 2026-12-22, macOS 27.3). The `NSRunningApplication`s in it may be read anywhere.
  `Grouping` (`Sources/TaskManKit/Grouping`) takes the processes and a `[RunningApp]` list and places each process by the first step that matches. Its rules beyond the three steps:
  - **Apps:** the Apps section lists apps with a Dock icon (`activationPolicy == .regular`), as `taskman-bench`'s `regularApps()` reads them. Menu-bar apps fall to "Background processes", with their helpers.
  - **Shared coalitions:** an app started from a terminal shares the terminal's coalition. The coalition step gives it to the app with the lowest pid (the terminal, which made the coalition); each app still leads its own group.
  - **No app:** grouped by resource coalition (each launchd job is one), led by the lowest pid. The group is in "macOS" when its leader's executable is under `/System`, `/usr` (not `/usr/local`), `/bin`, `/sbin` or `/Library/Apple`, or has no path (`kernel_task`); otherwise in "Background processes".
  - **Cost:** about 0.3 ms for 964 processes (release build, M3 Pro), so the Processes page regroups only when the pids or the apps change.
  - **Fixtures:** `taskman-bench fixture <app>...` records one from the running system (home paths anonymised); review its `expected` groups before committing it. `taskman-bench groups <app>` shows each member and the step that placed it.
- **Ending tasks:** apps via `NSRunningApplication.terminate()` / `forceTerminate()`; other processes via `kill(pid, SIGTERM)` / `SIGKILL`. Treat `EPERM` as "not supported yet" (SPEC 4.5).
  `TaskEnder` (`Sources/TaskManKit/Control`) is the only code that ends anything; the app target passes in the `NSRunningApplication` calls. Its rules:
  - **Same process:** just before each process is ended, its pid must still have the start time the list showed. Take the `EndRequest` when the user picks the command, so the sheet names what is ended.
  - **Is it gone?** Ask `PROC_PIDT_SHORTBSDINFO`. After a process exits, `proc_pid_rusage` and `kill(pid, 0)` still succeed, with the same start time, until its parent collects the exit status (probed 2026-12-21, macOS 27.3). `exec` keeps the start time.
  - **Apps:** End task asks the app to quit, waits up to 5 s, and ends the rest of the group only once the app has gone (after 1 s for helpers to leave by themselves). An app that stays, for example to ask about unsaved work, keeps its helpers. Force end does not wait.
  - **Other programs in a group:** `OtherPrograms` finds what is not the app's own, by whether it has a controlling terminal (`e_tdev` of `PROC_PIDTBSDINFO`, read when the command is picked, not by the sampler), then by path. Paths alone would make Chrome ask every time: `GoogleUpdater` runs from the home folder. In doubt it asks: also for a process without a path (its executable was deleted), and for one that shares the leader's executable but was not started by it (two `node` servers). `taskman-bench groups <app>` prints what End task would ask about.
  - **Never in a group:** `kernel_task`, `launchd` and TaskMan. If a group's leader belongs to another user, nothing in the group is ended, also once that leader has exited.
  - **Restart:** `RestartedAgents` reads which programs launchd starts again from the plists in `/System/Library/LaunchAgents` (`KeepAlive` true, or `SuccessfulExit` false), once, after the first frame. Restart takes the place of End task and Force end (such a process always comes back), and ends only that process, with SIGTERM, then SIGKILL after 5 s, and never a quit request: Finder asked to quit exits successfully, and launchd leaves it closed. launchd starts a job again within 0.1 s, but holds back one with `KeepAlive` true that ran for less than 10 s (7.9 s measured 2026-12-23, macOS 27.3), so `TaskEnder.notRestarted` waits 12 s before it says so; a quit of TaskMan does not wait for that.
  - **End Process Tree** walks parent pids in the snapshot (`EndRequest.trees`). Everything ends together, because an interactive shell ignores SIGTERM and would keep its children, except that what an app started, anywhere in the tree, waits until that app has quit. Apps are the ones in `runningApplications`, not told by path: a helper or tool inside a bundle is none. Not offered where Restart shows; Finder selected beside other rows is restarted.
  - **An app's main process**, as a row inside its expanded group, stands for the whole app (`EndRequest.row`).
  - **Quitting:** TaskMan quits only once running commands are done (`applicationShouldTerminate`), and never calls `NSApp.terminate` from a main-actor task: a waiting quit would block the tasks it waits for.
- **Hotkey:** Carbon `RegisterEventHotKey`, `kVK_Escape` (0x35) with `controlKey | shiftKey`. Needs no Accessibility permission. When the last window closes and the hotkey is on, the app delegate switches to `NSApp.setActivationPolicy(.accessory)`.
  When another app holds the keys exclusively, a shared registration returns `noErr` but is never called, so `HotKey` first tries an exclusive one, which is refused (`eventHotKeyExistsErr`), and lets it go again.
  A process that posts a key event (`taskman-bench post-hotkey`) must stay alive for a moment: events of one that exits at once never arrive.
- **Space-saving malloc:** `Info.plist` sets `MallocSpaceEfficient=1` through `LSEnvironment`. Three alternating launches a side (2026-12-22, macOS 27.3): 31.2–31.6 MiB against 42.5 MiB with the window closed, 1.79–1.90 % CPU against 1.62–1.70 %, launch and hotkey times within their spread.
  Apple does not document the variable, and only launches through Launch Services get it: an executable started directly from a shell uses more memory.
- **Startup list:** read plists from the three launchd folders with `PropertyListSerialization`. Don't shell out to `launchctl` or `sfltool` (slow, and some need admin).
- **Homebrew detection:** check whether `/opt/homebrew/Caskroom/taskman` exists.

## Benchmarks: how each budget is measured

- **P5:** `taskman-bench` runs 200 sampler passes back to back after 20 warm-up passes (SPEC §5) and reports p50/p95 using signpost intervals.
  A pass reads every process and every coalition total. `make bench-1hz` runs passes once a second, for information only; P3 budgets that cost.
  Each timed pass is a signpost interval (`samplerPass`, category `bench`), visible in Instruments. `--json` prints the result as a `bench.json` result object.
- **P1–P4:** `scripts/bench.sh` launches the release build through Launch Services (`open`) with `TASKMAN_BENCH=1` and waits 10 s. P3's CPU is the CPU time the app used over 60 s divided by the time elapsed, read twice with `taskman-bench cputime <pid>` (`proc_pid_rusage`): exact, where `top`'s 1 s samples round and drift against the app's 1 s tick (12.61 % against `top`'s 12.46 % on one process over 20 s). P1 still averages `top -l 62 -s 1` with the first two samples dropped (SPEC §5); ticket 10 can propose the same change for it.
  P3 and P4 come from 3 launches, after one untimed launch unless P6 ran: P3 over each launch's first 60 s, P4 right after as the median of 5 `phys_footprint` readings from `footprint <pid>`, 2 s apart; each budget's value is the median of the launches. Several launches, not a longer window: on 2026-12-19 a 60 s average moved by about 0.04–0.08 points within a run, against about 0.23 points between launches of one build, so one 5-minute launch was less certain than three 60 s ones. Memory was flat from 60 s to 300 s; growth is P9's.
  P1, P2 and P7 run in the last launch: P2 is read 70 s after the window closed, whether or not P1 runs.
  The app marks its window non-restorable (`AppDelegate`): otherwise AppKit snapshots the window whenever the app loses focus, and the freed 8.5 MiB buffer stays in the footprint, so P4 read about 20 or 29 MiB depending on whether anything took focus during the run.
  Then it sends SIGUSR1, on which the app in bench mode closes its window, and repeats for the background numbers (P1, P2). In bench mode the hotkey is on, whatever the saved choice, so the app stays.
  The script checks that the PID it measures is this build's TaskMan.
- **P6, P7:** with `TASKMAN_BENCH=1` the app writes signposts as JSON lines to stdout (`App/BenchMode.swift`), and the script collects them.
  P6 runs over 5 launches, after one untimed launch, from `launch` (the process's creation, from the kernel) to `firstData` (the first frame that shows a snapshot, committed and on screen): median, with the max alongside. `firstFrame` (the window's first frame) is recorded too.
  The app calls `BenchMode.dataRendered()` when the first snapshot is drawn, and `BenchMode.rendersData` is true; in bench mode the app stops if the call is made without the flag.
  If P6 misses, first try showing the window immediately and filling it from the first sampler pass, and other speed-ups that leave the design as it is; then report the numbers and propose a budget (the maintainer's instruction, and rule 4's design rule).
  For P7, `taskman-bench post-hotkey` posts the Ctrl+Shift+Esc key event from a separate process and prints the post time; the script reports the median of 5, with the max alongside. P7 runs from that post time to the app's `windowVisible` signpost, with both times on the same clock (`mach_continuous_time`, which signposts use).
  Posting key events needs Accessibility permission for Terminal, granted on the dev machine only. Without it P7 counts as missed, so `make bench` fails. TaskMan itself never needs or asks for Accessibility permission.
- **P8, P9:** manual. Record results in `docs/checks.md`.
- Run benchmarks on the reference machine (SPEC §5) on mains power, with no other heavy apps open. CI checks correctness (tests, fixtures) and P10, which does not depend on the machine; the other budgets are too noisy on shared runners.

## Testing conventions

- Grouping is tested against JSON fixtures in `Tests/TaskManKitTests/Fixtures/` (pid, ppid, uid, responsible pid, coalition id, path). Add a fixture for every grouping bug you fix.
- Accuracy tests (A1–A5) run against the live system and compare with `top`, `sysctl` and `footprint` output. Mark them with the `.liveSystem` tag so they can be skipped in CI if a runner restricts them. A1 and A2 cover only the current user's processes (SPEC §6).
- Use Swift Testing (`import Testing`) for new tests.
- Test the sampler's tick loop on `ManualClock`, never with real sleeps: a slow CI runner made those fail at random.
  Give such tests `.timeLimit(.minutes(1))`, so that a loop that gets stuck fails instead of hanging the run.

## Working in a session

Everything a new session needs is in the repository: this file, `SPEC.md`, `docs/spikes.md`, `docs/checks.md` and the
history of merged pull requests (`gh pr list --state merged`). Start with "Where things stand" at the end of this
file.

- **The maintainer:** decides scope, budgets and merges. Report in plain words, with measured numbers. Ask before
  anything outward-facing (pushing, opening or commenting on pull requests) unless asked to do it; merge only when
  told; never push to `main`.
- **Launches:** benches and checks open TaskMan's window in front of the maintainer. Say so before a batch of
  launches, and stop only the processes you started, by pid. Bench on mains power under `caffeinate -dimsu`.
- **Seeing the app:** check every visual change on screen before saying it looks right, next to Apple's own apps
  (Finder's list view, Activity Monitor). In the Claude desktop app, computer use works in the background on TaskMan
  (`io.github.criseda.taskman`). Without it, and without Screen Recording permission (`screencapture` fails), a
  temporary probe in the app can capture its own window: resolve `CGWindowListCreateImage` with `dlsym`, call it
  with the window's number, option `1 << 3` and image option `1 << 0`, write a PNG to a scratch folder, and remove
  the probe afterwards. `cacheDisplay` and `CALayer.render(in:)` leave out system materials, so they mislead.
- **Finding where a budget goes:**
  - memory: `footprint <pid>` (by category), `heap <pid>` (by class), and
    `open -n --env MallocStackLogging=1 …` then `malloc_history <pid> -callTree` (live allocations by stack);
  - time: the signposts of `BenchMode`, in Instruments;
  - by experiment: build variants with one part removed, in a scratch worktree (`git worktree add --detach`), and
    measure each over several launches. They are for measuring only, never for shipping.
- **AppKit lessons that cost time:**
  - in a window that uses Auto Layout (the split view's), every view a table adds with
    `translatesAutoresizingMaskIntoConstraints` gets an engine of its own (`TableCell`);
  - `NSOutlineView` posts a did-collapse notification for every open row under the one being closed, while it is still
    at work: changing its rows then throws. Follow the user in `expandItem` and `collapseItem` instead, which triangles,
    keys and VoiceOver all go through. It also does not keep its items alive: release them only after updating it;
  - `NSTableView` asks for the frame of a section heading's cell with column -1;
  - AppKit swallows exceptions, and the app may crash later somewhere unrelated: test with
    `-NSApplicationCrashOnExceptions YES`. After a crash, macOS asks at the next launch whether to reopen the windows,
    before `applicationDidFinishLaunching`; `-ApplePersistenceIgnoreState YES` skips the question;
  - a header cell ignores its font for plain titles and draws the sorted title in its own small bold
    (`HeaderTitle`).
  - a cell that draws any colour is kept in memory in full colour, and one with only grey text in far less: painting the
    lightest tint behind every number cost about 5 MB, so `TableCell` sets its tint as the layer's background.

## Tickets (order: "Next, in order" below)

| # | Ticket | Area | Done when |
|---|---|---|---|
| 1 | Project scaffold | repo | Xcode project, Core package, Makefile, CI running `make lint test`; app shows an empty window |
| 2 | Process sampler | `Processes/`, `Sampler/` | Snapshot with all processes; A1, A2 pass; P5 < 5 ms |
| 3 | System sampler | `System/` | CPU per core with P/E, memory and pressure, disk and network totals; A3–A5 pass |
| 4 | Grouping | `Grouping/` | Fixtures for Safari, Chrome, VS Code and Discord pass (SPEC 4.1) |
| 5 | Details page (built as the Processes tab) | `App/Tables`, `App/Views` | SPEC 4.2; P8 checked |
| 6 | Processes page and the window (sidebar, keys, heat map) | `App/Views` | SPEC 4.0, 4.1 |
| 7 | Performance page | `App/Graphs` | SPEC 4.3 |
| 8 | Ending tasks | `Control/` + UI | SPEC 4.5 |
| 9 | Startup apps page | `Startup/` + UI | SPEC 4.4 |
| 15 | Details columns: Status, CPU time, Command line, Kind, Publisher, Preventing sleep | `Processes/` + UI | SPEC 4.2's added columns, and Preventing sleep on the Processes page (4.1); P5 and P3 measured with each column shown |
| 16 | GPU and Network columns | `Processes/` + UI | SPEC 4.9, after a spike on reading them without privileges; P5 and P3 measured with each column shown |
| 17 | Freeze the list with Ctrl, Refresh Now | `App/Tables`, `App/Model` | SPEC 4.0's two criteria (issue #47) |
| 10 | Hotkey, background mode, menu bar | `App/Hotkey` | SPEC 4.6, 4.7; P1, P2, P7 pass |
| 11 | Updates | `App/Updates` | SPEC 4.8 |
| 12 | Bench harness | `scripts/`, `taskman-bench` | `make bench` covers P1–P7, P10 and writes `bench.json` |
| 13 | Release pipeline + cask | `scripts/release.sh`, tap | Tagging `vX.Y.Z` produces the zip and appcast; cask from SPEC Appendix A installs it |
| 14 | README + comparison table | docs | SPEC sections 7 and 8 |

Ticket 12 can start right after ticket 2, so budgets are enforced from early on. Tickets 15, 16 and 17 were added after the others were numbered; "Next, in order" says when they come.
Publisher reads code signatures with the Security framework, which `TaskManKit` may not import: the ticket either reads them in the app target or asks the maintainer to allow Security in the kit.

**Where things stand:** Phase 0 is done (docs/spikes.md).
- **Ticket 1:** done. Xcode project, `make build`, `run`, `lint` and `format`. CI runs lint, tests and Debug and Release app builds.
- **Ticket 2:** done. `actor Sampler` makes one `Snapshot` per tick (processes with CPU % and disk rates, coalition totals with rates and process counts) and stops when its consumer leaves. A1 and A2 pass (`SamplerTests`); P5 passes.
- **Ticket 3:** done. Each `Snapshot` carries a `SystemSample` (per-core ticks with P/E kinds, memory breakdown and pressure, physical disk and network counters) and `SystemRates` from the second snapshot on. A3, A4 and A5 pass; P5 includes the system read.
- **Ticket 4:** done. `Grouping` places each process under its app (responsible pid, then coalition, then bundle path) or in "Background processes" or "macOS" by coalition; fixtures for Safari, Google Chrome, VS Code and Discord pass. The Processes page uses it.
- **Ticket 5:** done. The Processes tab, which becomes the Details page in ticket 6 (SPEC 4.0): a table over `ProcessListing` (`Sources/TaskManKit/Processes/ProcessList.swift`), flat or as a tree (View menu), with search above the table. Sampling starts at launch and stops while the window cannot be seen. Each tick re-sorts in about 0.2 ms and redraws only the visible cells whose text changed. P3, P4 and P6 are judged from here on.
- **Ticket 6:** done. The window follows SPEC 4.0, in the AppKit shell above: sidebar pages (Startup apps is left out until ticket 9 builds it: `Page.built`; Settings is a page too, at the bottom), the search in the title bar, ⌘1–⌘4 and Ctrl+Tab, Update Speed, Always on Top, type-select, ←/→ and a row menu. The Processes page is a table over `Grouping` and `GroupListing` (`Sources/TaskManKit/Grouping/GroupList.swift`): coalition totals for a group whose coalition is its alone, the heat map in the accent colour, the machine's totals in the headers. CPU is a share of the whole machine on both pages. The running apps are read off the main thread (`LiveModel`), and grouping runs again only when the processes or the apps change. P3 is measured on the Processes page, which reads coalition totals but no thread counts.
- **Ticket 8:** done for the 0.1 preview. `TaskEnder` ends processes and groups safely (issue #19's rules); `EndTasks` (`App/EndTasks.swift`) runs it from the toolbar, the row menus and the keys, with the sheet and a notice under the list. End Process Tree, Restart (`RestartedAgents`) and Run New Task (`App/RunTask.swift`, `RunTarget`) followed for v1, so ticket 8 is complete.
- **Ticket 7:** done for the 0.1 preview: graphs of CPU, memory, each disk and each connected network with their figures, Logical Processors and Copy (`App/Views/PerformancePage.swift`, `App/Graphs`, `Sources/TaskManKit/System`: `PerformanceHistory`, `PerformanceFigures`, `ClockSpeed`, `DiskInfo`). Summary View comes after the preview. The maintainer also approved for after it (2026-12-22): a GPU graph, memory type and composition bar, load by core type, the top apps for a resource, reading a past value by pointing at the graph, and a notice when the Mac slows down against heat.
- **Ticket 10:** `BackgroundMode` (`App/Hotkey`) turns the hotkey, the menu-bar item and staying open without a window on and off together: the first launch asks, Settings changes it. The closed window is kept, not freed, so the hotkey shows it at once (issue #20); the maintainer raised P2 from 30 to 35 MB for that and approved the space-saving malloc setting (2026-12-22, 31.2 MiB measured). Opened by macOS at login with the hotkey on, TaskMan makes no window until it is asked for.
- **Ticket 12:** done. `make bench` writes `bench.json`. P3, P4, P5, P6 and P10 are judged (CI checks P10). P1, P2 and P7 are judged since ticket 10.
- **Ticket 13:** built for the 0.1 preview: `scripts/release.sh`, the Release workflow and the cask, which a test install from a local zip checked. The appcast comes with ticket 11.

**Next, in order** (the maintainer's decision, 2026-12-21; it replaces the table's order):
1. For the 0.1 preview (SPEC §8, GitHub milestone "0.1 preview"): ticket 8 (End task and Force end; rules in issue #19), ticket 10 (hotkey and background; issue #20), ticket 7 (the four graphs), ticket 13 (zip and cask, no appcast yet).
2. For v1: the rest of ticket 7, then 17, 9, 15, 16, 11, 14, and the appcast part of 13.

- TaskMan stays ad-hoc signed: no Developer ID for now (the maintainer's decision, 2026-12-21).
- P6's budget is 400 ms (the maintainer's decision, 2026-12-22; 0.1.0 measured 305.8 ms). Launch time depends on how
  awake the processor is: one version took about 296 ms with a core busy and 325–365 ms on a quiet Mac. Keep new work
  off the launch path (after the first frame).
- Manual checks marked "not run yet" in `docs/checks.md` are the maintainer's to run, or yours with computer use.
