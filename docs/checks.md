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
| §5, architecture | Sampling stops when no one consumes snapshots | T | `SamplerTests` "… stops when the consumer leaves", "stops when the consumer's task is cancelled" | pass, 2026-12-22, M3 Pro, macOS 27.3 |
| §4.1, §4.2 | CPU and disk numbers come with the first snapshot, for processes and groups | T | `SamplerTests` "ticks at its interval, every snapshot has rates …" | pass, 2026-12-22, M3 Pro, macOS 27.3 |
| Architecture | A tick more than one interval late (the Mac slept, a stall) starts rates afresh and skips missed ticks; a less late one keeps the timeline | T | `SamplerTests` "woken more than one interval late …", "a tick less than one interval late …", "the Mac sleeps during the warm-up …" | pass, 2026-12-22, M3 Pro, macOS 27.3 |
| §6 A3 | Total CPU % within ±2 points of `top`'s "CPU usage" (user + sys), under steady load | T (reference machine; skipped on CI runners) | `LoadTests` "A3: total CPU % matches top within ±2 points" | pass 6 of 6, 2026-12-18, M3 Pro, macOS 27.3 |
| §6 A4, §4.3 | P/E core counts equal `hw.perflevel0/1.logicalcpu`; every core labelled P or E | T (reference machine; skipped on CI runners) | `SystemTests` "A4: P and E core counts match hw.perflevel*" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.3 | The labels sit on the right cores: background-QoS load lands on the cores labelled E | T (reference machine; skipped on CI runners) | `LoadTests` "cores labelled E are the ones background work runs on" (fails with the labels reversed) | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §6 A5 | Physical memory total equals `hw.memsize` | T | `SystemTests` "A5: total memory is exactly hw.memsize" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.3 | Memory breakdown (App, Wired, Compressed, Cached) agrees with `vm_stat`; pressure with `kern.memorystatus_vm_pressure_level` | T | `SystemTests` "memory breakdown agrees with vm_stat; pressure with sysctl" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.3 | Disk totals count physical disks: an uncached 32 MiB write shows up | T (reference machine; skipped on CI runners) | `SystemTests` "disk writes appear in the disk totals" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.3 | Network totals count physical interfaces only (no loopback, `utun`, bridges) and equal `netstat -b` | T | `SystemTests` "network counters: physical interfaces only, and the same numbers as netstat" | pass, 2026-12-18, M3 Pro, macOS 27.3 |
| §4.2 | Other users' processes show "—" for CPU %, Memory, Threads and Disk; the tooltip text is "Needs admin helper (v1.1)" | T | `ProcessListTests` "other users' processes show — …" | pass, 2026-12-18 |
| §4.2 | Status, CPU time, Command line, Kind, Preventing sleep: what each shows, only for whom macOS allows, read only while shown; no environment variable in a command line | T | `ProcessDetailsTests`, `ProcessSamplerTests` "what only some columns show is read only when asked for", "a stopped process is suspended until it continues …", `ProcessListTests` "columns that were not read are blank", `GroupListTests` "a group prevents sleep when any of its processes does …" | pass, 2026-12-24, M3 Pro, macOS 27.3 |
| §4.1, §4.2 | The header menu's columns on both pages; Publisher; "Not responding" for a hung app; a command line's tooltip | M | "Details page" 1, 2, 6 and 7, "Processes page" 9 below | pass, 2026-12-24, M3 Pro, macOS 27.3, driven from inside the app, with a hung test app; "Intel" not run: that Mac has no Rosetta |
| §4.9 | GPU and Network: rates, groups, tints, totals and texts; both for every user's processes; short connections counted, and none within this Mac; read only while shown | T | `GPUAndNetworkTests`, `ProcessSamplerTests` "what only some columns show is read only when asked for" | pass, 2026-12-24, M3 Pro, macOS 27.3; the GPU's own test does not run on CI, whose Macs do not report its use |
| §4.9 | GPU and Network on screen, on both pages | M | "Processes page" 10 below | partly, 2026-12-24, M3 Pro, macOS 27.3, driven from inside the app, in dark and light, with a `git clone` as the traffic; 2026-12-28: a video in Safari raises its Network (the maintainer); not run yet: VoiceOver, and a VPN (none at hand) |
| §4.10 | The inspector reads everything about one process whatever the columns read, and nothing about one that has exited | T | `ProcessDetailsTests` "the inspector …" | pass, 2026-12-24, M3 Pro, macOS 27.3 |
| §4.10 | The inspector on screen, its button and keys, Force clicks, and lists that keep still during a press | M | "Inspector" below | partly, 2026-12-24, M3 Pro, macOS 27.3: Force clicks passed with real presses (the maintainer: 100 presses, logged, each did what step 3 says); the rest of steps 1–4 driven from inside the app, in dark and light; 2026-12-28: open again after a relaunch passed; not run yet: VoiceOver |
| §4.2 | Search filters by name, PID or bundle ID as you type | T | `ProcessListTests` "search filters by name, PID or bundle ID, ignoring case", "tree mode nests by parent pid; a search keeps the matches' ancestors" | pass, 2026-12-18 |
| §4.2 | Sorting by each column; tree rows nest by parent pid and collapse | T | `ProcessListTests` "sorting: …", "tree rows run depth first, …", "a process whose parent is gone is a root in tree mode" | pass, 2026-12-18 |
| §4.2 | Flat list and tree toggle; the eight columns, sortable; the "—" tooltip on screen; search as you type | M | "Details page" below | pass, 2026-12-21, M3 Pro, macOS 27.3 (the maintainer) |
| §4.1, §4.2 | User names and bundle IDs read in the background (#22): names on Details, the first search, Go to Details and the selection during it | M | "Processes page" 5 and 8, "Details page" 1 and 4 below | pass, 2026-12-22, M3 Pro, macOS 27.3, driven from inside the app (Finder and Raycast; also with updates paused): the first search held the main thread for 58 ms, later ones for 30–53 ms |
| §4.1, §4.2 | CPU is a share of the whole machine: the per-core figure over the logical cores | T | `ProcessListTests` "CPU % is a share of the whole machine …", `GroupListTests` "text in Windows' units …" | pass, 2026-12-20 |
| §4.1 | Group rows show their coalition's totals only while the coalition is the group's alone; otherwise the sum of their members; a lone process of another user shows "—" unless alone in its coalition | T | `GroupListTests` "a group shows its coalition's totals only while …", "without coalition totals …" | pass, 2026-12-20 |
| §4.1 | Sections in order (Apps, Background processes, macOS), sortable, members under expanded groups; search by name, PID or bundle ID | T | `GroupListTests` "sections in order …", "search keeps a group …", "sorting by name …" | pass, 2026-12-20 |
| §4.0 | Heat map: share of the machine's total to tint level; header totals (CPU busy %, memory used %, disk MB/s) | T | `GroupListTests` "heat levels step up …", "header totals …" | pass, 2026-12-20 |
| §4.0 | Update Speed intervals: High 0.5 s, Normal 1 s, Low 4 s, Paused stops the sampler; a new interval applies to the next ticks | T | `UpdateSpeedTests` | pass, 2026-12-20 |
| §4.0 | When Ctrl holds the lists still: from the press to the release, never without TaskMan being active | T | `ListHoldTests` | pass, 2026-12-23, M3 Pro, macOS 27.3 |
| §4.0 | Refresh Now takes one sample at once, and the next follows an interval later | T | `SamplerTests` "Refresh Now …" | pass, 2026-12-23, M3 Pro, macOS 27.3 |
| §4.0, §4.9 | Network figures that arrive later: added to a snapshot without changing the rest; shown at once at Low | T | `GPUAndNetworkTests` "Network figures that come later …", `SamplerTests` "nettop's first rates …" | pass, 2026-12-26, M3 Pro, macOS 27.3 |
| §4.0 | Holding Ctrl and Refresh Now in the app | M | "Window and keys" 11 and 12 below | partly, 2026-12-23, driven from inside the app with a stand-in for the Ctrl key: both lists kept still while the graphs went on, and caught up; ⌘R and F5 at Low and Paused. 2026-12-28: Ctrl-click and Ctrl+Tab passed, with key and mouse events sent from outside the app; 2026-12-24: holding the real key passed (the maintainer), and the line under the title at three window widths, from inside the app; 2026-12-26, driven from inside the app: Refresh Now while Paused with Network shown, then Details or Performance within half a second |
| §4.0 | Sidebar, page keys, search in the title bar, type-select, ←/→, row menu, Update Speed, Always on Top | M | "Window and keys" below | partly: the menu items and their keys (⌘1–⌘4, ⌃⇥, ⌃⇧⇥, ⌃⌘S, ⌥⌘T, ⌘F) were checked from inside the app, 2026-12-20; the rest passed 2026-12-21 (the maintainer), except VoiceOver, not confirmed yet |
| §4.0, §4.1 | The Processes page on screen: sections, icons, heat map, header totals, expanding, Go to Details, Resource Values | M | "Processes page" below | pass, 2026-12-21, M3 Pro, macOS 27.3 (the maintainer); step 3 with the totals above the names: pass, 2026-12-24, M3 Pro, macOS 27.3, driven from inside the app, in dark and light |
| §4.4 | The three folders' plists by app; publisher, when it runs, state and use; search | T | `StartupTests` | pass, 2026-12-24, M3 Pro, macOS 27.3 |
| §4.4 | The switch's commands, quoting, order, and what each changes | T | `StartupTests` "an app's switch …", "the commands …", "a label cannot …" | pass, 2026-12-24, M3 Pro, macOS 27.3 |
| §4.4 | The Startup apps page on screen, the switch, System Settings, showing files in Finder | M | "Startup apps page" below | partly, 2026-12-24, driven from inside the app: step 1 in light, dark and the smallest window, and step 3, passed; the password for an item with a lock passed (the maintainer); 2026-12-28: of step 2 the two Finder buttons, and of step 6 the button, which opens Login Items, passed; step 3 through accessibility, with the fix that lets VoiceOver press the switches, passed except logging out and in; 2026-12-30, through accessibility, with an item made for it: step 5 (macOS loaded it, and the row said On) and the rest of step 6 passed; step 7 not run yet |
| §4.5 | End task sends SIGTERM and Force end SIGKILL; a process that ignores SIGTERM is reported as still running | T | `TaskEnderTests` "End task sends SIGTERM …", "a process that ignores SIGTERM …" | pass, 2026-12-21, M3 Pro, macOS 27.3 |
| §4.5 | Nothing is ended unless the pid still has the start time the list showed; the message says it has already exited | T | `TaskEnderTests` "a reused pid is refused …", "a process that exited after the list was drawn …", "an app whose pid was reused …", "a member whose pid was reused …" | pass, 2026-12-21, M3 Pro, macOS 27.3 |
| §4.5 | Ending an app ends its group, and only once the app has quit; never `kernel_task`, `launchd` or TaskMan as part of a group | T | `TaskEnderTests` "fixtures: ending an app covers exactly its group", "a group's request …", "an app is asked to quit first …", "an app that does not quit …" | pass, 2026-12-21, M3 Pro, macOS 27.3 |
| §4.5 | Other users' processes: nothing is sent, and the message is "Owned by root — not supported yet" | T | `TaskEnderTests` "another user's process …", "a root helper that leaves with its app …" | pass, 2026-12-21, M3 Pro, macOS 27.3 |
| §4.5 | Several rows: each process is ended once, and one app that stays open holds up no other | T | `TaskEnderTests` "rows selected together …", "several rows …" | pass, 2026-12-21, M3 Pro, macOS 27.3 |
| §4.5 | End task asks first when a group holds programs that are not the app's own; the app's helpers, updaters and editor extensions do not count | T | `OtherProgramsTests` over `Fixtures/*.json`, `EndRulesTests` "only End task on one Processes row …" | pass, 2026-12-21, M3 Pro, macOS 27.3 |
| §4.5 | End Process Tree covers the process and all its descendants, each once, never TaskMan; what an app started ends only once the app has quit; the sheet names them | T | `EndTreeTests` | pass, 2026-12-23, M3 Pro, macOS 27.3 |
| §4.5 | Restart shows for the user's processes that launchd starts again, signals only that process, kills it if it does not leave, and says when it does not come back | T | `RestartTests` | pass, 2026-12-23, M3 Pro, macOS 27.3 |
| §4.5 | Run New Task finds apps by name, and files and folders by path, and says what it cannot find | T | `RunTargetTests` | pass, 2026-12-23, M3 Pro, macOS 27.3 |
| §4.5 | End Process Tree, Restart and Run New Task in the app | M | "Ending tasks" below, steps 12–14 | partly, 2026-12-23: Restart of Finder and of the Dock, and TextEdit asking about unsaved text when its tree is ended, passed (the maintainer). Driven from inside the app: the rest of step 12; of step 13 the words and the sheet for Finder; of step 14 the sheet in light and dark, a name that fits several apps, opening an app by path, and cancelling during the search. 2026-12-28, with the keyboard: ⌘N, typing at once, an unknown name, and Escape passed, and Browse… opens the file picker and fills in the folder picked there; End Process Tree on a process of root (step 12) shows the notice and ends nothing; VoiceOver not run yet |
| §4.5 | ⌫ does nothing just after typing a name | T | `EndRulesTests` "⌫ just after typing a name …" | pass, 2026-12-21, M3 Pro, macOS 27.3 |
| §4.5 | The toolbar, row menu, keys, sheets and notice | M | "Ending tasks" below | partly, 2026-12-21, M3 Pro, macOS 27.3: steps 1–6 passed. 2026-12-22, driven from inside the app: steps 7, 9, 10 and 11 passed (TaskMan quit between 4 and 5 s after its window closed), and of step 8 the search field and the bar in light mode; 2026-12-28: the sheet in light mode passed; VoiceOver not run yet |
| §4.6 | The hotkey is off until the user accepts; asked once; a login launch with it on opens no window | T | `HotkeySettingTests` | pass, 2026-12-22, M3 Pro, macOS 27.3 |
| §4.6 | The hotkey needs no Accessibility permission, and shows the window | T (reference machine) | `scripts/bench.sh P7` | see the ticket 10 pull request |
| §4.6, §4.7 | The question, closing to the background with sampling stopped, the hotkey, Settings, the menu-bar item, Open at login | M | "Hotkey and background" below | partly, 2026-12-22, driven from inside the app: steps 1–4, 6, 8 and 9 passed; 2026-12-28: of step 5 the menu, with Show and Hide, passed; 2026-12-30: the item is readable in light and dark mode, on a wallpaper that keeps the menu bar's icons white in both; dark icons on a light menu bar, and VoiceOver, not run yet; step 7 only with a simulated login launch |
| §4.8 | Homebrew's copy is never updated by TaskMan; at most one check a day; versions compared by number | T | `UpdateRulesTests` | pass, 2026-12-24, M3 Pro, macOS 27.3 |
| §4.8 | The daily check, the notices, installing with one click, Homebrew's command, and what must be refused | M | "Updates" below | partly, 2026-12-25, M3 Pro, macOS 27.3, driven from inside a test copy with a local list and a test key: steps 1–6 and 8–11 passed; 2026-12-30: Copy Command, through accessibility, copies the command; not run yet: VoiceOver, and an update from GitHub |
| §4.1 (D4) | Coalition memory matches Activity Monitor | M | "Coalitions vs Activity Monitor" below | pass, 2026-12-28, M3 Pro, macOS 27.3 |
| §4.3 | Memory numbers match Activity Monitor's Memory tab | M | "System numbers vs Activity Monitor" below | 2026-12-28, M3 Pro, macOS 27.3: Memory Used failed at `7803fff`, about 0.7 GB too low, and is fixed in #73; the rest passed |
| §4.3 | Uptime and swap equal `sysctl`'s, process and thread counts agree with `top`'s, interface addresses equal `ifconfig`'s | T | `PerformanceTests` "up time and swap …", "process and thread counts …", "addresses equal …" | pass, 2026-12-22, M3 Pro, macOS 27.3 |
| §4.3 | 60 s of history in a buffer of fixed size; gaps where nothing was sampled | T | `PerformanceTests` "a ring buffer …", "the buffer holds 60 s …", "time without sampling is a gap …" | pass, 2026-12-22 |
| §4.3 | The chip's name, core types, caches and clock speeds, on this Mac and for other chips' layouts | T | `ClockTests` | pass, 2026-12-22, M3 Pro, macOS 27.3. The layouts of M4 and later come from published reports: no such Mac was at hand |
| §4.3 | Each disk's and network's entry and figures; the startup disk's equal `diskutil`'s | T | `PerformanceTests` "each disk and connected network …", "a disk's name …", "the startup disk's …" | pass, 2026-12-22 |
| §4.3 | The GPU's entry, figures and history; its speeds match the states macOS counts, on this Mac | T | `PerformanceTests` "the GPU …" | pass, 2026-12-24, M3 Pro, macOS 27.3 |
| §4.3 | The GPU on screen | M | "Performance page" 8 below | partly, 2026-12-24, M3 Pro, macOS 27.3, driven from inside the app: dark, light, a small window and Summary View passed, with computing and drawing loads; VoiceOver not run yet |
| §4.3 | The Performance page's layout and graphs | M | "Performance page" below | partly, 2026-12-22, driven from inside the app: steps 1–3 passed; step 4 passed (the maintainer); steps 5 and 6 not run yet; of step 7, 2026-12-23: the switch, filmed, the button, the double click, a page change, ⌘F, the saved size, full screen and quitting in Summary View passed; 2026-12-28: the row's menu passed |
| §5 P2, P4 | The window keeps its size and position across launches, though it is not restorable (`AppDelegate`) | M | "Window frame" below | partly: a saved frame is restored at launch, 2026-12-18, M3 Pro, macOS 27.3; pass, 2026-12-28: moved, resized, quit and opened again |
| §3, §5 P10 | The release zip: a valid ad-hoc signature, arm64 only, the right version, no `get-task-allow`, under 10 MiB | T | `scripts/release.sh`, on every release | pass, 2026-12-22, macOS 27.3, Xcode 27.3 (a trial 0.1.0, 0.27 MiB) |
| §4.8, §8 | The list of versions: signed with the key in `Info.plist`, as is the zip it names, and only the new version in it; the zip built from the tagged commit; nothing is published otherwise | T | `scripts/publish.sh`, on every release | pass, 2026-12-25, a rehearsal with a stand-in for `gh` and a test key: refused: a wrong key, a damaged zip, a zip built from another commit, two drafts, missing symbols, a version that is not newer, a tag that is not on this Mac, a missing and a published release; and a 0.1.0 updated itself from the result; not run yet: with the real key, a draft and an attestation on GitHub |
| §3, §8 | The `taskman` cask installs the zip; macOS blocks the first launch until Open Anyway | M | `brew install --cask criseda/tap/taskman`, then open TaskMan | partly, 2026-12-22: installed from a local zip through a temporary tap, and Gatekeeper rejects the app (`spctl`); 2026-12-28: macOS blocks 0.1.0 downloaded with Safari and offers Open Anyway (the maintainer); the published cask is installed on the maintainer's Mac (0.1.0, 2026-12-22) |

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

2026-12-28, macOS 27.3, TaskMan / Activity Monitor: logd 22.5 / 22.5 MB, mds_stores 37.1 / 37.1, opendirectoryd 14.5 / 14.5 (one process each); WindowServer, 2 processes, 700.4 / 678.0. Pass.

### System numbers vs Activity Monitor (§4.3)

On the reference machine:

```sh
swift build -c release --product taskman-bench
.build/release/taskman-bench system
```

Open Activity Monitor → Memory tab at the same time. Physical Memory must be equal. Memory Used, App Memory, Wired Memory, Compressed and Cached Files must each be within 0.1 GB (both sides move while you read them), and Memory Pressure must have the same colour (normal is green).
Then the CPU tab: with nothing heavy running, "CPU total" should be close to Activity Monitor's System + User.
Record the date, the macOS version and the pairs of numbers below.

2026-12-28, macOS 27.3, `7803fff`, TaskMan / Activity Monitor in GB: Physical 18.00 / 18.00, App 1.24 / 1.22, Wired 2.39 / 2.39, Compressed 2.33 / 2.33, Cached 2.50 / 2.51, pressure normal and green; **Memory Used 5.95 / 6.66: fails.** Over seven readings the gap was 0.63 to 0.74 GB.
CPU total 7.0, 7.4, 7.9 and 6.7 % / System + User 8.4, 9.4, 8.0 and 7.6 %, read one after the other: close.
Activity Monitor's Memory Used is all memory less the free and the file-backed pages (`vm_stat`), so it also counts purgeable memory and the 0.60 GB macOS sets aside at startup (`hw.memsize` − `hw.memsize_usable`).
With that fixed (#73), Memory Used read 9.91 / 9.80, 9.84 / 9.84 and 9.83 / 9.81. The first pair, just after Activity Monitor opened, is 0.11 apart.

### Performance page (§4.3)

1. ⌘2: CPU, Memory, each disk and each connected network, each with a small graph and its value. Selecting one shows its large graph and figures. Check light and dark mode, the smallest window size, and that the second line of a disk or network is dashed. The large graph has a labelled line every 10 % and every 10 s. The CPU's live numbers are on the left, the chip's specifications beside them, or below in a narrow window.
2. View → Change Graph To → Logical Processors: a graph for each core with its own grid lines, labelled P, E or S. The same command is in the graph's right-click menu, with Copy. The graphs move one step with each sample; Paused holds them still.
3. Minimise the window for 10 s: the time is a gap in the line.
4. Plug in a USB stick: it appears as a disk of its own with its name, type and size, and its graph moves while a file is copied to it. Eject it: the entry goes away, and if it was selected, CPU is shown. (Pass, 2026-12-22, M3 Pro, macOS 27.3, the maintainer.)
5. Connect Ethernet with Wi-Fi on: both are listed, each with its own graph and addresses.
6. VoiceOver reads each row's name and value, the large graph's current and highest values, and each row of the core table.
7. Click Summary View below the list: the window shrinks to the list and that button, now Full View, without sidebar and toolbar, in one step. Click Full View: it is as it was, in the same place. The same by double-clicking a row, from View → Summary View (ticked while on) and the row's right-click menu. In Summary View, ⌘1, ⌘3, ⌘, and ⌘F bring the full window back; the green button does not go full screen. Quit in Summary View: the next launch opens at the full size. On other pages, and in full screen, the command is grey; full screen has no Summary View button either.
8. Select GPU: the utilisation graph, a flatter one of memory below it, and the figures, two by two, beside the cores and maximum speed. Scroll a long page in a browser: Utilisation and Graphics rise together. Run something that computes on the GPU, such as a local language model: Utilisation rises well above Graphics, and Speed towards the maximum. ⌘C copies all of it.

### Window frame (§5 P2, P4)

The window is marked non-restorable, which keeps AppKit's focus-loss snapshot out of the app's memory. Its size and position must still come back:

1. `make run`, then move the window and resize it.
2. Quit with ⌘Q, then `make run` again: the window opens where it was, at the same size.
3. `defaults read io.github.criseda.taskman "NSWindow Frame main"` shows the new frame.

### Window and keys (§4.0)

`make run`, then:

1. The window opens on Processes. The sidebar lists Processes, Performance, Startup apps and Details, in that order, and Settings at the bottom, a page like the others (⌘, shows it too); the search field is in the middle of the toolbar, level with the window's buttons. The window opens at 960×640 the first time. The list, not the search field, has the keyboard focus.
2. ⌘1 to ⌘4 show each page; Ctrl+Tab goes to the next page and Ctrl+Shift+Tab to the previous one, wrapping around.
3. The toolbar's sidebar button narrows the sidebar to its icons, which stay where they are while the names fade, with each page's name as a tooltip, and widens it again. ⌃⌘S, View → Collapse Sidebar and dragging the sidebar's edge shut do the same. The button stays beside the window's buttons at every size; quit and relaunch: the choice is kept, and so is the width with names. Narrow the window: icons under 720 points, no sidebar under 640; widen it: your choice is back. (2026-12-22: the button, dragging with mouse events, the animation, the widths and the relaunch checked from inside the app, and by the maintainer with the mouse; each icon's tooltip text and accessibility label read through the accessibility API. Not yet: listening with VoiceOver.) Narrow the window: the search field shrinks, then becomes a magnifier button that opens it.
4. Drag the window by the empty part of the title bar: it moves.
5. On either list, type the first letters of a name: the first row that starts with them is selected. On the Processes page, → expands the selected group, ← collapses it, and ← on a process inside a group selects the group. On the Details page in tree mode the same keys work on parents.
6. Right-click a row outside the selection: that row is selected and its menu opens. Show in Finder reveals the app (Processes page) or the executable. Select several rows with ⌘-click: Show in Finder reveals them all.
7. View → Update Speed: High updates twice a second, Low every 4 seconds, Paused stops the numbers changing, also when you switch between Processes and Details; quit and relaunch: the choice is kept. Back on Normal, the numbers change every second again.
8. Window → Always on Top: the window stays above other apps' windows; quit and relaunch: still on.
9. File → Close (⌘W) closes the window, and quits unless the hotkey is on. The menus carry check marks for the current page, Update Speed, Show Processes as Tree (Details only) and Always on Top.
10. VoiceOver (⌘F5): on the Processes page it reads the headers with their totals ("CPU, 12 %"), a group as "Safari (14)" with its level and whether it is expanded, and each cell's value; on the Details page each cell. Turn VoiceOver off with ⌘F5.
11. Hold Ctrl on Processes, then on Details: rows, order, numbers and header totals keep still, and catch up on release. Meanwhile Ctrl-click opens the row's menu, Ctrl+Tab goes to the next page, which shows its data, and a search still filters. Open TaskMan with Ctrl+Shift+Esc: the list is up to date, also while Ctrl is still down. Hold Ctrl and switch to another app: the list goes on. On Performance the graphs never stop, and have no gap afterwards. After about half a second "Paused while you hold Ctrl" stands under the page's title, and nothing else in the toolbar moves, also in the smallest window; a quick Ctrl+Tab does not show it. View has a grey line "Hold Ctrl to Pause the List".
12. At Low, View → Refresh Now (⌘R, or F5, with fn where the keys control the Mac) changes the numbers at once. While Paused it does too, once, and Paused stays ticked; the Network column goes blank and fills in a second or two later, while everything else keeps still, also when you change page meanwhile. Holding the key down refreshes once.

### Processes page (§4.1)

`make run`, then:

1. Three sections in order, each headed with its count: Apps, Background processes, macOS. Every process macOS registers as an app has its icon, in every section and on the Details page, as in Activity Monitor: Raycast and other menu-bar apps, Control Center, Window Manager; helpers and daemons have none. An app opened or quit while the window is open gains or loses its icon within a second or two. A group's name ends with its process count, as in Windows: "Safari (14)"; a single process has none. Rows are sorted by CPU, highest first, and hold their places while their numbers barely move. Columns keep their widths when the window grows; the spare room stays empty on the right, as in Windows.
2. CPU, Memory and Disk cells are tinted in the system accent colour, stronger for higher values and lightest at 0, so each column is a solid block; change the accent colour in System Settings → Appearance and the tint follows. Selected rows are not tinted. Text stays readable in light and dark mode.
3. The header is the system's own, as in Finder's list view: frosted when rows scroll under it, the sorted column's title in bold with its arrow, one unbroken line along the bottom, and dividers as tall as both lines of text. On both pages the arrow is to the left of the names above numbers, which do not move when you sort, and at the right edge for Name and the other left-aligned columns. Above each title but Name's and Preventing sleep's stands the machine's total, ending where the numbers below it end, also in the sorted column. A click on a total sorts like one on its title, and a drag from it moves or resizes the column. With the button held on either, the whole header cell is highlighted, total and title, and moves as one when dragged, in line with the column's rows; the other columns slide aside with their rows, and the line along the bottom never breaks. Total, title and numbers end on one line, clear of the divider. Every column can be made nearly as narrow as its numbers. Its titles are as large as the rows' text, easy to read at a normal viewing distance, and in light and dark mode the titles and totals stay readable. On both pages, sort by each column: no title is cut short.
   After the CPU, Memory and Disk titles, in bold and ending where the numbers below end, the machine's totals: CPU about the same as Activity Monitor's System + User, Memory used % as Activity Monitor's Memory Used over Physical Memory, and disk MB/s.
4. Each app's row expands (disclosure triangle, double-click, or →; ⌥-click also works) to its processes: Safari to its WebContent and other helpers. Groups of one process have no disclosure button.
5. Right-click → Go to Details on Safari: the Details page opens with Safari's process selected and scrolled into view. With a search that hides it, the search is cleared first.
   Quit and relaunch, search "com.apple.Safari" and choose Go to Details on Safari: the process is selected and the search stays.
6. Right-click → Resource Values → Memory → Percents: Memory shows percentages of the Mac's memory; Disk likewise. The choice is kept after a relaunch.
7. Type "safari" in the search field: only Safari's group remains, with all its processes. Type "webkit": Safari's group, expanded to the matching processes only.
8. Quit and relaunch, select a menu-bar app under Background processes and paste its bundle ID into the search field: the row is found within a moment and is still selected.
9. Right-click the header: the menu shows and hides each column except Name. With Preventing sleep shown, an app that plays sound says Yes, also while its group is closed, and clicking that title puts those rows first in each section.
10. With fresh settings this page shows Network and not GPU, and Details neither. Right-click the header and show GPU here and both on Details: they fill within a second. Play a video in a browser: its GPU and Network rise, and Network is about the total in the header. WindowServer and mDNSResponder have values too. **Use Safari for the video:** macOS hides its connections from other programs, and no automated test finds that. With a VPN on, its program's own traffic counts as well, so the rows can add up to more than the header.

### Startup apps page (§4.4)

1. ⌘3: a row for each app with a plist in `~/Library/LaunchAgents`, `/Library/LaunchAgents` or `/Library/LaunchDaemons`, apps first, then items that belong to none, under their label. Publishers and icons fill in within a second. Nothing scrolls sideways, also in the smallest window. End Task is grey.
2. Click a row: it opens and shows each item, with a switch of its own when there are several. Show Program in Finder and Show Plist in Finder select the files; the row's right-click menu does the same for all of them.
3. Put a plist with `RunAtLoad` and `/bin/sleep 300` into `~/Library/LaunchAgents`, and press ⌘R: Not loaded, with a Settings… button. In Terminal, `launchctl disable gui/$(id -u)/<label>`, then ⌘R: Off, with a switch. Turn it on: `sleep` runs, and the row shows its CPU and disk. Turn it off: `sleep` goes on, and the row says "Off from the next start". Log out and in: it does not run. Remove the plist.
4. The switch of an item with a lock: macOS asks for a password. Cancel: nothing changes and no error shows. Again, with the password: it changes; turn it back.
5. An item that is off both here and in System Settings: turn it on here. Either macOS loads it now and the row says On (it then does not start at the next login, as the note under the list says), or the row stays off and says to turn it on in System Settings first; once that is done and it is turned on here, the message is gone.
6. Open System Settings opens General → Login Items. Change an item there and come back: the row follows.
7. VoiceOver reads each row, says whether a click shows or hides its details, and names each switch and lock.

### Ending tasks (§4.5)

`make run`, and open Terminal with a program running in it, such as `python3 -m http.server`. TaskMan started from a terminal's own window is in that terminal's group: end another one.

1. With nothing selected, End Task in the toolbar is grey; it turns active as soon as a row is selected, and grey again on another page (passed 2026-12-22, driven from inside the app). Select an app with nothing special running (VS Code without a program in its terminal): End Task ends it at once, with all its processes.
2. Select Terminal, End Task: the sheet says "End “Terminal” and 1 other program? This also ends Python." Cancel: nothing ends.
3. End Task again and confirm: Terminal asks its own question. Within about 5 s the bar under the list says Terminal is still running, and the program still runs. The bar's ✕ closes it.
4. ⌘⌫ on Terminal: the sheet says "Force end …" and "Unsaved work will be lost." Confirm: Terminal, its shell and the program are gone.
5. Details page: type a letter to jump to a row and press ⌫ at once: nothing happens. Wait 2 s and press ⌫: the sheet asks. Select several rows and press ⌦ (fn-⌫): the sheet names them all.
6. ⌫ on a process of root, such as opendirectoryd: no sheet; the bar says "Owned by root — not supported yet".
7. Right-click a row: End Task (with "…" on the Details page) and Force End… come first and act as the toolbar's. The toolbar button's arrow offers Force End….
8. ⌫ in the search field only deletes text. In light mode the sheet and the bar are readable. VoiceOver reads the sheet and announces the bar.
9. Expand Terminal's group, select its main process and End Task: the same sheet as in step 2. Cancel.
10. End Task on `loginwindow` (Processes page, macOS): the sheet warns that it can log you out. **Cancel.**
11. End Task on Terminal, confirm, and close TaskMan's window at once: TaskMan quits by itself within about 5 s (Terminal is asking its own question), not at once and not never.
12. In Terminal, run `bash -c 'sleep 500 & sleep 501 & wait'`. Details page, right-click that `bash`: End Process Tree… The sheet says "End “bash” and the 2 processes it started?" and names them. Confirm: all three are gone. With an app started from the shell (`/System/Applications/TextEdit.app/Contents/MacOS/TextEdit &`) and unsaved text in it, the app asks first and the bar says it is still running. Finder's row has no End Process Tree. On a process of root the bar says it is not supported yet.
13. Select Finder on the Processes page: the toolbar and the row's menu say Restart, and neither offers Force End (the toolbar button has no arrow). Restart acts at once: Finder's windows close, and Finder is back in the list within a second or so, with another PID. On the Details page, and with ⌫ or ⌘⌫, it asks "Restart “Finder”?" first. The same for the Dock. With Finder and another app selected, the button says End Task with its arrow, and the sheet says that macOS starts Finder again.
14. ⌘N, File → Run New Task… and the toolbar button open the sheet with the keyboard focus in the field. "safari" and Return opens Safari; "~/Documents" and "Desktop" open the folders; "nosuchapp" says so in the sheet, which stays open; Browse… fills in what is picked; Escape closes it. ⌘N also works with the window minimised. VoiceOver reads the sheet and announces the problem.

### Hotkey and background (§4.6, §4.7)

`defaults delete io.github.criseda.taskman hotkey`, then `make run`:

1. A sheet asks "Open TaskMan with Ctrl+Shift+Esc?" while the list behind it updates. Not Now: closing the window quits TaskMan, and the next launch does not ask again. Delete the setting again, relaunch, and choose Turn On.
2. Close the window: the Dock icon goes, the app used before is in front, and TaskMan's CPU time in Activity Monitor stops growing.
3. Ctrl+Shift+Esc in another app: the window comes to the front with the keyboard focus on the list, and its numbers update. The same with the window minimised, and when it is open behind another app.
4. TaskMan → Settings… (⌘,): the window shows the Settings page, also when it was minimised. Turn the shortcut off: the menu-bar item goes, and closing the window quits.
5. The menu-bar item offers Show TaskMan or Hide TaskMan, and Quit TaskMan. It is readable on light and dark menu bars. VoiceOver reads it as "TaskMan".
6. With the window closed, open TaskMan again from Finder or Spotlight: the window comes back; no second copy starts.
7. Turn on Open at login, log out and in: TaskMan is in the menu bar without a window, and Ctrl+Shift+Esc opens it. With the shortcut off, its window opens at login. Turn it off again: TaskMan is gone from System Settings → General → Login Items.
8. With another app holding Ctrl+Shift+Esc exclusively, choose Turn On in the first launch's question: the Settings page opens and says the keys are not available, and closing the window quits. Once the keys are free, the next launch has the hotkey.
9. Hide TaskMan, from the menu-bar item, while Force end asks: nothing is ended, and End task works when the window is back.

### Updates (§4.8)

With a release build whose `Info.plist` has a lower version, a test key and a local list of versions (`SUFeedURL`), signed
again with `codesign -f -s -`; the list comes from Sparkle's `generate_appcast --ed-key-file`. A new list each day is not
needed: `defaults delete <bundle id> updates.lastCheck` makes the next opening check again.

1. Some seconds after the window opens, "Update to x.y.z" appears in the toolbar in the accent colour, and in the menu-bar item's menu. No window opens by itself. Relaunch the same day: the notice is there at once, and the server gets no request. In the narrowest window End Task stays, and the notice is behind the arrows.
2. Click the notice: a small window shows the progress, TaskMan quits and opens again as the new version, without another question. The same from the menu-bar item with the window closed.
3. TaskMan → Check for Updates…: Sparkle's window shows what is new. Skip This Version removes the notices. With the newest version it says so.
4. Change one byte of the zip, or a word of the list: the update is refused with a message, and the old version stays.
5. Without the server: nothing at launch, a message from the menu, and the next opening tries again. With a server that has no list, the next try is a day later.
6. With `/opt/homebrew/Caskroom/taskman`: the notice ends in "…" and opens a sheet with `brew upgrade --cask taskman`; Copy Command copies it. Nothing is downloaded, also from the menu.
7. Settings: with the switch off, opening TaskMan sends no request. VoiceOver reads the notice, the sheet and the switch.
8. With a server that answers after 7 s, click the notice during the day's check: "Checking for updates…" opens at once, and the update follows. Cancel there installs nothing.
9. Click the notice in the menu-bar item with Run New Task open: its sheet closes and the update goes through.
10. With Always on Top, TaskMan → Check for Updates…: Sparkle's window is in front, and the main window is on top again once it closes.
11. A list with a bad signature is still refused when `SUInitialFailedFeedSigningValidationDate` in the app's defaults is more than 20 days old.

### Details page (§4.2)

`make run`, then:

1. The table lists every process, sorted by CPU %, highest first. Columns: Name, PID, Status, CPU %, Memory, Disk read, Disk write, which fit the default window (960×640) without scrolling sideways. The numbers change every second; the selected row and the scroll position stay.
2. Click each column header: the rows sort by it; click again to reverse. Quit and relaunch: the sort and the column widths and order are kept.
   Right-click the header: the menu hides and shows each column except Name, and a hidden column stays hidden after a relaunch.
3. Rows of other users (root, `_windowserver`, …) show "—" in CPU %, Memory, Threads, both Disk columns, CPU time and Command line. Hovering a "—" shows "Needs admin helper (v1.1)".
4. On the Details page, ⌘F focuses the search field. Typing "safari", a PID, or a bundle ID such as "com.apple.Safari" narrows the list with each key; clearing it brings every row back. The first search after a launch does not hold up typing; matches by bundle ID may follow a moment later.
5. View → Show Processes as Tree (⌥⌘T): processes nest under their parents (`launchd` near the top), each parent with a disclosure triangle that collapses and expands it, as on the Processes page: also ←, →, and ⌥-click for everything under it. A parent that is opened again has its children as they were. A search in tree mode keeps each match's parents. The choice is kept after a relaunch.
6. Right-click the header and show User, Threads, CPU time, Command line, Kind, Publisher and Preventing sleep: each fills within a second, Publisher a moment later. Hovering a command line shows all of it. Play a sound in an app: Preventing sleep says Yes for that app, not for coreaudiod. In Terminal, run `sleep 100` and press Ctrl+Z: its Status is Suspended until `fg`.
7. When an app hangs (the pointer turns into the spinning wheel over it), its Status becomes Not responding some 15 seconds after a click it did not answer, and Running again once it answers.

### Inspector (§4.10)

`make run`, on a Mac with a Force Touch trackpad, then:

1. On Processes and on Details, the button at the right end of the toolbar and ⌥⌘I open and close the panel; the View menu says Show or Hide Inspector. On Performance, Startup apps and Settings it is hidden and the button is grey. Quit with it open: it is open after a relaunch.
2. Select a process of yours, one of root, a group and several rows: the panel follows, with "—" for what macOS does not give, "Main process of …" for the group, and "3 Selected". A long command line has Show All. With updates paused, another row still fills in.
3. Close it. Force click a row: it opens for that process before you let go. Force click another: it shows that one. Click any row once: it closes. Force click a row twice: it opens and closes. Open it with the button and click other rows: it stays, and follows. Force click one, then click: it closes.
4. With Update Speed at High, hold the button down on a row for some seconds: the row stays selected, the list keeps still, and catches up on release. Dragging over rows selects them, ⌘-click adds one, and double-clicking a group opens it.
5. VoiceOver reads the panel's facts with their names, and the toolbar button as "Inspector".

## Manual records

### P8 — scrolling 1,000 rows during live updates (Instruments, Hitches)

Method: build the release app (`make build`) and open it, with the Details page (⌘4) sorted by CPU so rows move every second. In Instruments, choose the Animation Hitches template and attach to the running TaskMan. Record for 30 s while scrolling the whole table up and down with the trackpad, fast and slow. Pass: Instruments reports no hitches or hangs. Record the date, the macOS version and the number of rows.

2026-12-28, M3 Pro, 120 Hz, macOS 27.3, about 800 rows, `7803fff`, scrolled for 30 s by scroll events sent from outside the app, at four speeds and never as far as an end of the list: no hitch and no hang. Of 3,355 frames, 3,350 stayed on screen for one refresh (8.3 ms) and 5 for two (16.7 ms).
Pass. With a trackpad: not run yet.

