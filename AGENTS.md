# AGENTS.md — How to work on TaskMan

Read `SPEC.md` first. It defines what v1 is, the performance and accuracy budgets, and what "done" means.
This file tells you **how** to build it.

**Read the matching file before you start:**

| Before you… | Read |
|---|---|
| change anything in `TaskManKit`, or call a macOS API for system data | `docs/system-apis.md` |
| run or change a benchmark, or read `bench.json` | `docs/benchmarks.md` |
| release, or update Xcode | `docs/releasing.md` |
| change something a manual check covers | `docs/checks.md` |
| question a decision D1–D4 | `docs/spikes.md` (Phase 0 measurements) |

Keep this file short: it is read in every session. Details go in the files above, and what a finished ticket did stays in its pull request.

## Repository layout

- `App/`: the macOS app target, UI only. A folder-synchronised group in `TaskMan.xcodeproj`: new files need no project edit. `Model/` (snapshots, page, search), `Views/` (SwiftUI pages), `Tables/` (the one table both lists use), `Graphs/`, `Hotkey/` (hotkey, background mode, menu-bar item), `Updates/` (Sparkle).
- `Sources/TaskManKit/`: all system data, no UI. `Sampler/`, `Processes/`, `System/`, `Grouping/`, `Control/` (ending tasks, Run New Task), `Startup/`, `Util/`. `PrivateAPI.swift` is the **only** place private symbols are declared.
- `Sources/taskman-bench/`: the command-line tool behind the benchmarks and the grouping fixtures.
- `Tests/TaskManKitTests/`, `scripts/`, `docs/`. `spikes/` holds the Phase 0 experiments, neither built nor shipped.
- `Info.plist` has only the keys Xcode cannot generate. `AppIcon.icon` is an Icon Composer document.

## Commands

| Task | Command |
|---|---|
| Build the app; build and open it | `make build`, `make run` (`CONFIGURATION=Debug` for a debug build) |
| Tests, lint, fix formatting | `make test`, `make lint`, `make format` |
| Sampler benchmark (P5), seconds, no window | `scripts/bench.sh P5` |
| All budgets, about 8 minutes, opens windows | `make bench`; `scripts/bench.sh P6 P3 P4` for some |
| README's comparison with Activity Monitor and TMOG, about 20 minutes, opens windows | `scripts/compare.sh` |
| Release zip, publishes nothing | `make release VERSION=x.y.z` |
| Sign and publish the drafted release; the maintainer runs it | `make publish VERSION=x.y.z` |

## Workflow rules

1. **One ticket per PR.** Keep changes inside the ticket's area. Don't refactor unrelated code.
2. Before opening a PR run `make lint test`. **Benchmarks run once per release, not per PR** (the maintainer's decision, 2026-12-22: they took more time than the work):
   - an ordinary PR needs none on the maintainer's Mac; CI runs the tests and checks P10;
   - a PR that changes how TaskMan reads system data (the sampler and what it calls in `TaskManKit`) also runs `scripts/bench.sh P5`, which takes seconds and opens no window; say the result in the PR, with the work count (instructions a pass) of the branch and of `main`;
   - before each release, run all budgets (`make bench`, about 8 minutes) once, on the commit to release, at a time when the maintainer does not need the Mac. Those are the numbers the README table uses.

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
- The Startup apps page is a SwiftUI form like Settings, not a table: the maintainer rejected a table there (2026-12-24, "too much of an excel spreadsheet").
- Graphs are Core Animation layers (`GraphLines`), redrawn once per sample: they step, as Windows' and Activity Monitor's do. Smooth scrolling was built and looked odd to the maintainer (2026-12-22): do not bring it back.
  Not a `Canvas`: with the page's graphs in canvases the app's footprint was 146 MB, against 29 MB with layers, at the same 3.6 % CPU (2026-12-22, one 20 s run each).
- `TaskManKit` must not import SwiftUI or AppKit (Foundation, Darwin and IOKit only), so it stays testable and benchmarkable on its own.
- Updates (`Updates`, SPEC 4.8): Sparkle's own schedule stays off, as it is a timer that also runs with the window closed.
  TaskMan checks when the window opens, at most once a day, and only then makes Sparkle's updater. Benches never check.
- Ending a task never blocks the UI. Show errors inline.
- **App shell (decision D3, revised 2026-12-20):** a plain AppKit application (`main.swift`) whose `AppDelegate` owns the window, the menus, the hotkey and the activation policy. SwiftUI draws the sidebar and the pages; tables are `NSOutlineView` through `NSViewRepresentable`.
  - The window is built as Apple's own apps build theirs: `NSSplitViewController` with a sidebar item, and a unified `NSToolbar` with the standard `NSSearchToolbarItem` (the maintainer's choice over a cheaper plain field). Not SwiftUI's `NavigationSplitView` and `.searchable` (slower to launch), nor a hand-drawn title bar (it hid its own controls).
  - `MainSplitViewController` shows the sidebar with names, as icons, or not at all, as `SidebarLayout` decides: one `List` at two widths, its edge moved by `CADisplayLink`, because AppKit animates a sidebar only when it hides. The sidebar starts below the title bar, and its button is a navigational toolbar item.
    The maintainer rejected two other builds (2026-12-22): a narrow full-height sidebar, which pushed the sidebar button into the overflow menu, and a separate strip of icons, which showed two sidebars at once during the change. Film such a change (capture the window every 20 ms), do not only compare the two ends.
  - The menu bar (`MainMenu`) and the task buttons in the toolbar are built after the window's first frame. Keep new work off the launch path in the same way (P6).
  - Commands for a page go in the page's header row or the toolbar, as in Apple's apps.
  - The inspector (SPEC 4.10) is a split view item made when first shown (P6). It reads its process through `Sampler.inspect`,
    not through the columns' needs.
- **Other users' processes (decision D1):** they get identity (name, PID, user, path, coalition) but no per-process numbers. The Details page shows "—" (SPEC 4.2).
  GPU and Network are the exceptions (SPEC 4.9): macOS gives them for every process, Network through its own `nettop`.
  Coalition totals appear only on Processes-page rows where SPEC 4.1 allows them. Each tick, check that a single-process row's coalition still has exactly that one process.

## macOS traps

The costliest ones; `docs/system-apis.md` has the rest.

- **CPU times** (`ri_user_time`, `ri_system_time`, coalition CPU) are Mach ticks, not nanoseconds: convert with `Util/MachTime.swift`, or CPU % reads about 40× too low.
- **Other users' processes** (about a third) refuse almost every per-process call with `EPERM`. Show what is available, never crash.
- **Private symbols** are resolved with `dlsym` in `PrivateAPI.swift`, never `@_silgen_name`, and added to `PrivateAPI.allSymbols`. A missing one disables only its feature.
- **`NSWorkspace.runningApplications`** is read on the main thread only, whatever its header says: a background read crashes when an app starts or quits.
- **Grouping** never walks parent pids: XPC services are children of launchd.
- **Ending tasks** goes through `TaskEnder` only, which checks that a pid is still the same process just before each signal.
- **Command lines and environments** can hold secrets: never save the first, never show the second.

## Testing conventions

- Grouping is tested against JSON fixtures in `Tests/TaskManKitTests/Fixtures/` (pid, ppid, uid, responsible pid, coalition id, path). Add a fixture for every grouping bug you fix.
- Accuracy tests (A1–A5) run against the live system and compare with `top`, `sysctl` and `footprint` output. Mark them with the `.liveSystem` tag so they can be skipped in CI if a runner restricts them. A1 and A2 cover only the current user's processes (SPEC §6).
- Use Swift Testing (`import Testing`) for new tests.
- Test the sampler's tick loop on `ManualClock`, never with real sleeps: a slow CI runner made those fail at random.
  Give such tests `.timeLimit(.minutes(1))`, so that a loop that gets stuck fails instead of hanging the run.

## Working in a session

Everything a new session needs is in the repository: this file, `SPEC.md`, `docs/spikes.md`, `docs/checks.md` and the
history of merged pull requests (`gh pr list --state merged`). Start with "What is left" at the end of this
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
  - `beginUpdates` on a table makes its header's views again, and AppKit never frees about 25 objects of each: with rows moving
    every second, about 80 MB a day. The lists move and insert rows without it (`applyTree`). The outline then asks for rows
    between two steps, so its data source answers from `RowTreeProgress`: answering from the final rows crashed when a search
    removed many (2026-12-28). A check that reads every row after each update hides that crash;
  - AppKit never frees a disclosure triangle, and makes new ones after a reload and for each new table: `TaskOutlineView`
    hands them out again;
  - in a window that uses Auto Layout (the split view's), every view a table adds with
    `translatesAutoresizingMaskIntoConstraints` gets an engine of its own (`TableCell`);
  - `NSOutlineView` posts a did-collapse notification for every open row under the one being closed, while it is still
    at work: changing its rows then throws. Follow the user in `expandItem` and `collapseItem` instead, which triangles,
    keys and VoiceOver all go through. It also does not keep its items alive: release them only after updating it;
  - a table reads the mouse itself while the button is down: it drops the events of a Force click, and tells of a new
    selection only on release. `TaskOutlineView.mouseDown` follows the press first, and `refresh` waits until it ends;
  - `NSTableView` asks for the frame of a section heading's cell with column -1;
  - AppKit swallows exceptions, and the app may crash later somewhere unrelated: test with
    `-NSApplicationCrashOnExceptions YES`. After a crash, macOS asks at the next launch whether to reopen the windows,
    before `applicationDidFinishLaunching`; `-ApplePersistenceIgnoreState YES` skips the question;
  - a header cell ignores its font for plain titles and draws the sorted title in its own small bold
    (`HeaderTitle`);
  - once a header cell overrides `draw`, AppKit takes the header's glass away and paints it a flat grey. `TwoLineHeaderView`
    wipes the grey before the first cell and puts Apple's header material behind itself, in the clip view (a scroll view
    reorders its own subviews). Three other builds failed (2026-12-24): totals in a layer above AppKit's cells came apart
    from their titles in a drag; a header that draws its cells itself loses the drag; one that overrides `draw` at all no
    longer slides the other columns aside. Film a whole drag. AppKit also copies header cells byte for byte, so a Swift
    value stored in one crashes. A new total redraws only its own line (`totalChanged`): measuring and drawing every
    title each second was a quarter of the app's CPU use;
  - AppKit draws a large view (from 147,456 pixels) with the GPU, which costs about 93 MB: the two-line header took P4
    from 35 to 140 MB in windows wider than about 1,000 points. `main.swift` turns that off with AppKit's own
    undocumented setting `NSViewCanUseGPUAcceleration`. If P4 jumps after a macOS update, look there first:
    `footprint <pid>` shows it as "(graphics)";
  - a cell that draws any colour is kept in memory in full colour, and one with only grey text in far less: painting the
    lightest tint behind every number cost about 5 MB, so `TableCell` sets its tint as the layer's background.

## What is left

0.1.0, the first preview, is released (2026-12-22). Every ticket for v1 (1–19) is done: `gh pr list --state merged` has the details.
What is left for v1 is in SPEC section 8: the manual checks (`docs/checks.md`) and the release.

- For the Performance page, the maintainer also approved (2026-12-22, no version set): memory type and composition bar, load by core type, the top apps for a resource, reading a past value by pointing at the graph, and a notice when the Mac slows down against heat.
- TaskMan stays ad-hoc signed: no Developer ID for now (the maintainer's decision, 2026-12-21).
- Manual checks marked "not run yet" in `docs/checks.md` are the maintainer's to run, or yours with computer use.
