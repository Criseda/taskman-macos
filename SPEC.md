# TaskMan — Product Spec (v1)

A fast, open-source, Windows Task Manager–style system monitor for macOS.
Licence: GPL-3.0-only. Repo: `Criseda/taskman-macos`. Bundle ID: `io.github.criseda.taskman`.

> This file is the source of truth for **what** v1 is and **when it is done**.
> Budgets and acceptance criteria here are fixed: change them only with the maintainer's approval.

---

## 1. Goals

1. Feel familiar to anyone coming from Windows Task Manager, so a sysadmin's habits work: the same pages (Processes, Performance, Startup apps, Details), keys and cues (§4.0). Familiar, not a copy: it is drawn as a Mac app.
2. Answer "which **app** is slowing my Mac down?" by default, not "which of 1,000 processes".
3. Be measurably lighter than Activity Monitor and Task Manager OG (TMOG), and publish the numbers.
4. Look and behave like a native Mac app (SwiftUI/AppKit, system font, system colours, light and dark mode). Where Mac and Windows habits differ, both work.

## 2. Non-goals for v1

- Ending root-owned processes (needs a privileged helper, which in turn needs a Developer ID).
- Per-process CPU, memory, threads and disk for processes of other users (root and system accounts): macOS only gives these to a privileged helper.
- Per-process temperatures, power and frequency, energy impact. (Per-process GPU and network moved into v1 as §4.9, the maintainer's decision, 2026-12-20.)
- Turning on what is off in System Settings: macOS lets no other app do it. (Turning startup items on and off by launchd's own record moved into v1 as §4.4, the maintainer's decision, 2026-12-24.)
- Intel Macs, or macOS versions before 26.
- Mac App Store distribution (its sandbox forbids ending other processes).
- Telemetry or analytics of any kind.

## 3. Platform and distribution

| Item | Decision |
|---|---|
| Minimum OS | macOS 26 Tahoe |
| Architecture | arm64 (Apple Silicon) only |
| Language/UI | Swift 6 (strict concurrency), AppKit shell, SwiftUI pages, AppKit `NSOutlineView` for process lists |
| Signing | Ad-hoc (`CODE_SIGN_IDENTITY=-`); not notarised in v1 |
| Distribution | GitHub Releases zip, plus the `taskman` cask in `Criseda/homebrew-tap` |
| Updates | Sparkle 2 (EdDSA-signed appcast); Homebrew installs defer to `brew upgrade` |

## 4. v1 features and acceptance criteria

Each criterion must be covered by an automated test (T) or a scripted manual check (M) listed in `docs/checks.md`.

### 4.0 Window and keys: familiar to Windows Task Manager users
The window follows Windows 11's Task Manager, whose sidebar, toolbar search and command bar map onto a Mac window's sidebar and toolbar. A Windows habit should do the same thing here; the Mac way works too.
- Pages in a sidebar, in Windows 11's order: Processes, Performance, Startup apps, Details. The toolbar's sidebar button (also View → Collapse Sidebar, ⌃⌘S) narrows the sidebar until only its icons are left, and widens it again, as in Windows 11, and so does dragging its edge shut; the choice is kept (the maintainer's decision, 2026-12-22). It is one sidebar: the icons keep their places and colours while the names fade. It starts below the title bar, and the sidebar button always stays beside the window's buttons. A window under 720 points wide shows the icons by itself, and one under 640 no sidebar; there the button brings the icons back. Settings is at the bottom of the sidebar, as in Windows, and is a page of the window; ⌘, shows it too, and there is no separate Settings window (the maintainer's decision, 2026-12-22). The window can be as small as 600×420. (T for when, M for the look) TaskMan opens on Processes. (M)
- Ctrl+Tab and Ctrl+Shift+Tab go to the next and previous page; ⌘1 to ⌘4 go to a page. (M)
- One search field in the toolbar filters the page's list as you type; ⌘F focuses it and Escape clears it. (M)
- In lists, typing a name selects the first row that starts with it, ←/→ collapse and expand a group, and the right mouse button opens the row's menu. (M)
- Every list, header and control can be read and used with VoiceOver: each cell's text, each header with its total, and the Processes page's groups as an outline with levels. (M)
- Heat map on the Processes page: each CPU, Memory and Disk cell is tinted by its share of the machine's total, in one hue, the system accent colour, stronger for higher values; a cell at 0 has the lightest tint, so each column is a solid block, as in Windows (the maintainer's decision, 2026-12-22), and a value macOS does not give ("—") has none; the text stays readable in light and dark mode. Each of these column headers shows the machine's total above its name, as in Windows (for example "23%" over "CPU"), the total in bold and ending where the numbers below it end; the rest of the header is the system's own, but for the sort arrow, which on both pages stands to the left of a right-aligned name, so that sorting never moves the name (the maintainer's decision, 2026-12-24: on one line, the total made every column wider than its numbers). The Details page has no tint, as in Windows. (T for the share-to-tint steps, M for the look)
- A row's menu has Show in Finder (Windows' "Open file location") besides the actions of §4.5. (M)
- Several rows can be selected at once; the row's menu and §4.5's actions then apply to all of them. (M)
- View → Update Speed: High (0.5 s), Normal (1 s, the default), Low (4 s) and Paused, which stops the sampler. The budgets in §5 are measured at Normal. The choice is kept after a relaunch. (T for the intervals, M for the menu)
- Holding Ctrl keeps a list still, as in Windows: its rows, their order and their numbers stay as they are until Ctrl is released, and then catch up. Sampling and the graphs go on. Ctrl-click still opens the row's menu and Ctrl+Tab still changes page, and the list never stays still once TaskMan is no longer the active app (the maintainer's decision, 2026-12-23, issue #47). (T for when it holds, M for the list)
- View → Refresh Now (⌘R, and F5 for Windows habits) takes one sample at once. While Paused, it shows that sample and stays Paused (the maintainer's decision, 2026-12-23, issue #47). (T for the sample, M for the keys)
- Window → Always on Top keeps the window above other apps' windows, and is kept after a relaunch. (M)

### 4.1 Processes page (default view)
- Lists running apps with their helper and XPC processes grouped underneath, expandable. (T, M)
- CPU, on this page and the Details page, is a share of the whole machine, as in Windows: one fully busy core of 11 shows about 9 %, and the rows add up to the total in the header (the maintainer's decision, 2026-12-20). (T)
- Columns: Name, CPU, Memory, Disk (read+write/s) and Network (§4.9), as Windows opens (the maintainer's decision, 2026-12-24). A group's name carries its process count, as Windows writes it: "Safari (14)" (the maintainer's decision, 2026-12-20). Sortable by any column. Preventing sleep (§4.2) and GPU (§4.9) can be shown from the header's menu; a group row says Yes when any member does. (T for the name, M)
- Memory and Disk show values or percentages of the machine's total (right-click → Resource Values, as in Windows). (T for the percentages, M for the menu)
- Go to Details in a row's menu opens the Details page with that row's process selected and scrolled into view (an app row: its main process). (M)
- Grouping uses `responsibility_get_pid_responsible_for_pid`, then the process's resource coalition, then bundle path. (T)
- Group rows show the totals of the group's resource coalition, which include members owned by other users. (T)
- A row for a single process owned by another user shows its coalition's totals only while that coalition contains exactly that one process, re-checked every tick; otherwise it shows "—". (T)
- Grouping fixtures pass: helpers of Safari, Google Chrome, Visual Studio Code and Discord fold under their app. (T)
- Apps are listed in an "Apps" section; background processes without an app are grouped in a "Background processes" section, and macOS daemons in a "macOS" section (Windows' "Windows processes"). (T)

### 4.2 Details page
Every process, one row each (Windows' Details page).
- Flat list and tree view (toggle). (M)
- Columns: Name, PID, Status, CPU %, Memory, Disk read, Disk write. Sortable. They fit the default window without scrolling sideways (the maintainer's decision, 2026-12-24). (M)
- More columns, hidden until chosen in the header's menu (the sampler reads a column's data only while it is shown):
  - User and Threads. (T)
  - CPU time: the CPU time the process has used since it started, as in Windows' Details page. (T)
  - Command line: the program and its arguments, as in Windows' Details page, for the user's own processes; "—" for those of other users. The tooltip shows all of it. Arguments can hold passwords, so TaskMan never saves them, and never shows the environment variables that macOS returns with them (the maintainer's decision, 2026-12-23, issue #48). (T)
  - Kind: "Apple silicon", or "Intel" for a process running under Rosetta. (T)
  - Publisher: the developer named in the executable's code signature, "Apple" for Apple's, or "Unsigned"; read once per executable. (T)
  - Preventing sleep: Yes while the process holds a power assertion that keeps the Mac or its display awake (IOKit's `IOPMCopyAssertionsByProcess`). (T)
- Status: "Running", "Suspended" (stopped by a signal), or "Not responding" for an app with a Dock icon that has left a click or a key unanswered, as macOS judges it. (T; M for "Not responding")
- Processes owned by other users show "—" for CPU %, Memory, Threads and Disk, with the tooltip "Needs admin helper (v1.1)". (T for the values, M for the tooltip)
- Search filters by name, PID or bundle ID as you type. (T)

### 4.3 Performance page
Laid out as in Windows: a list of CPU, Memory, each disk, each connected network and the GPU, each with a small live graph and its current value; selecting one shows its large graph with its figures below, and what the hardware is at the top right. (M) Extended by the maintainer on 2026-12-22, who found one generic "Disk" and "Network" too bare.
- **CPU:** total graph; Change Graph To → Logical Processors (in the graph's right-click menu and the View menu) shows a per-core grid with each core labelled with its type: P, E, or S for the super cores of M5 and later. Below it, as in Windows, what changes in large type on the left (utilisation, each core type's current clock speed, processes, threads, up time) and what the chip is in small type on the right (for each core type the number of cores, maximum clock speed, and total L1 and L2 caches). At the top right: the chip's name. All of it is read from macOS, never from a list of chips; what macOS does not report, such as the system level cache, is not shown. (T for labelling, uptime, counts, speeds and caches; M for the grid)
- **Memory:** used/total, memory pressure (normal, warning, critical), breakdown into App, Wired, Compressed and Cached, and swap used. (T)
- **Disks:** one entry for each physical disk, appearing and disappearing as disks are plugged in and removed: read and write throughput graph, average response time, volume names, type (SSD, hard drive, USB drive, SD card), capacity and free space, with the model at the top right. No active time: macOS adds up overlapping operations, so it cannot be told. (T for the figures, M for plugging in)
- **Networks:** one entry for each connected physical interface, by the name System Settings gives it: send and receive throughput graph, link speed and IPv4/IPv6 addresses, read from the Mac itself (no network request). (T for the addresses, M for the graph)
- **GPU:** utilisation graph, and below it a flatter one of the Mac's memory the GPU uses, since it has none of its own. Figures: utilisation, graphics (the share of time spent drawing; the rest is computing, as for machine learning), current clock speed and memory in use; beside them its cores, maximum clock speed and the memory it shares; the chip's name at the top right. No graphs for copying and for encoding and decoding video, as Windows has: macOS does not say how busy those parts are. On a Mac that does not report its GPU's use, the entry is left out. (T for the figures, M for the graphs)
- Edit → Copy (⌘C) copies the selected resource's figures as text, as in Windows. (T)
- Summary View (the button below the list, the View menu, or double-clicking the list, as in Windows) shrinks the window to the small graphs and the button that restores it; the same again restores it. Not available in full screen. (M)
- All graphs keep 60 s of history in fixed-size ring buffers and move on by one step with each sample, as Windows' and Activity Monitor's do: smooth scrolling was built and rejected (the maintainer's decision, 2026-12-22). The large graph has a labelled line every 10 % and every 10 seconds; each core's graph has the same lines without labels, every 20 % when it is small. (T for buffers, M for the graphs)

### 4.4 Startup apps page
(Redesigned from a read-only table, the maintainer's decision, 2026-12-24.)
- A list as in System Settings, not a table: one row per app, for the plists in `~/Library/LaunchAgents`, `/Library/LaunchAgents` and `/Library/LaunchDaemons`. No sideways scrolling at any window size. (M)
- A row shows the app's icon and name (the plist's label when it belongs to no app), its publisher (the developer named in the program's code signature, "Apple" for Apple's, nothing when unsigned) and when it runs: "At login" (RunAtLoad), "Kept running" (KeepAlive) or "On demand". (T)
- **State:** On, Off, Not loaded (launchd does not have it, though it is not turned off there: usually it is off in System Settings), or Other session (an agent for the login window, for example). (T)
- **Switch:** turns the app's items on or off. (T for the commands, M for the switch)
  - Off applies from the next login or restart and stops nothing now, as in Windows. On takes effect now: what runs at login starts.
  - Items of the whole Mac (`/Library/LaunchDaemons`) have a lock and need an administrator's password, which macOS asks for: TaskMan never sees it.
  - A row that is not loaded has a button to System Settings instead.
- **Impact:** the CPU time and disk use of what is running, since it started, labelled as that. Not Windows' High, Medium and Low, which macOS has no record for. (T for the format, M for the values)
- A click on a row shows each item with its own switch, whom it runs for, its program, and buttons that show the program and the plist in Finder. (M)
- "Open System Settings" button opens Login Items. (M)

### 4.5 Ending tasks
- "End task" (SIGTERM, or `NSRunningApplication.terminate()` for apps) and "Force end" (SIGKILL, or `forceTerminate()`), from the toolbar, the row's menu and the keys. ⌫ and ⌦ (fn-⌫, Windows' Delete) are End task; ⌘⌫ is Force end (the maintainer's decision, 2026-12-21). (M)
- ⌫ does nothing just after typing a name to jump to a row, so correcting a typo never ends a task. (M)
- Before a signal is sent, the process must still be the one the list showed (same pid and start time); otherwise nothing is ended and the message says it has already exited. (T)
- Ending a whole app from the Processes page ends the app and its group. (T)
- End Process Tree in a Details row's menu ends the process and all its descendants, after asking. (T for the tree, M for the sheet)
- With several rows selected, End task and Force end act on each of them; a sheet names them all. (M)
- Finder, Dock and the other macOS processes that launchd restarts by itself show **Restart** in place of End task and Force end, as Windows does for Explorer: it ends the process, kills it if it has not exited after 5 seconds, and launchd starts it again (the maintainer's decision, 2026-12-23). (T for which rows and the kill, M for the command)
- File → Run New Task… (⌘N, and in the toolbar) opens an app, file or folder by name or path, as Windows' Run new task does. (M)
- Confirmation: from the toolbar or the row's menu, End task acts at once on the Processes page and asks first on the Details page, as in Windows. The exception (the maintainer's decision, 2026-12-21): when a row's group holds programs that are not the app's own, such as a dev server or `tmux` started in a terminal, it asks first; every sheet names those programs. It also asks first for `loginwindow`, and the sheet warns that ending it can log the user out (the maintainer's decision, 2026-12-22). From the keys it always asks. Force end always asks: Windows has no such command there, and it loses unsaved work. The sheet shows the process or app name. (T for when it asks, which programs it names and its words; M for the sheet)
- Processes not owned by the current user show a clear message ("Owned by root — not supported yet"), not a silent failure. (T)

### 4.6 Global hotkey (opt-in)
- First launch asks once: "Open TaskMan with Ctrl+Shift+Esc?" Default is **off** until the user accepts. Toggle in Settings. (M)
- Uses Carbon `RegisterEventHotKey` (no Accessibility permission). (T)
- While the hotkey is enabled, closing the window keeps TaskMan running as an accessory app with **sampling stopped**. (T, M)
- Optional "Open at login" toggle via `SMAppService.mainApp`. (M)

### 4.7 Menu-bar item
- Show/hide the window, "Update available" entry when relevant, Quit. (M)
- No live stats in the menu bar in v1 (keeps the background cost at zero).

### 4.8 Updates
- Checks the Sparkle appcast on launch (at most once a day) and from the menu "Check for Updates…". (M)
- Update notice appears in the window toolbar and the menu-bar item; installing is one click. (M)
- If installed through Homebrew (`/opt/homebrew/Caskroom/taskman` exists), show "Run `brew upgrade --cask taskman`" instead of self-updating. (T)

### 4.9 GPU and Network columns
Added by the maintainer, 2026-12-20, as in Windows' Task Manager.
- GPU and Network columns on the Processes and Details pages. Processes shows Network at first; the others are hidden until chosen in the header's menu. The sampler reads their data only while one is shown. A group row shows the sum of its members. (M)
- GPU: each process's share of the GPU's time over the last interval, from data macOS gives without privileges. It is shown for processes of every user, an exception to decision D1 (the maintainer's decision, 2026-12-24): WindowServer, which draws the screen, is often the largest. (T)
- Network: each process's sent plus received bytes per second, in Mbps as Windows writes it. It is shown for processes of every user, a second exception to decision D1 (the maintainer's decision, 2026-12-25). Traffic between programs on the same Mac is left out, as on the Performance page. (T)
- On the Processes page both have the heat map's tint and the machine's total in their header (§4.0): the GPU time of all processes, and the traffic of all physical networks, other users' included. (T for the shares, M for the look)
- The ticket starts with a spike: if either cannot be read for the user's own processes without privileges and within the private-API rules in AGENTS.md, it reports the numbers and stops for the maintainer's decision. P5 and P3 are measured with each column shown.

### 4.10 Inspector
A panel at the window's right edge with everything about the selected process, so that the lists can stay short (the maintainer's decision, 2026-12-24). It is closed until asked for.
- The button at the right end of the toolbar and View → Show Inspector (⌥⌘I) open and close it, on the Processes and Details pages; on the others it is hidden and the button is off. The choice is kept after a relaunch. (M)
- It shows the process's icon, name and publisher, its command line (as in §4.2; left out when it is only the program's path), its program with Show in Finder, and its status, PID, what started it, user, kind, CPU time, threads and whether it prevents sleep, whichever columns are shown and also while updates are paused. A value macOS does not give is "—". A group stands for its main process, and says so; several rows show only how many are selected. (T for the values, M)
- What it adds is read for that one process, and only while it is open. (M)
- A Force click on a row opens it for that process, or shows that process if it is open. After that, the next ordinary click in the list closes it, and so do another Force click on the same row and going to another page; it does not come back after a relaunch. Opened with the button or the menu, and without a Force click since, it stays and follows the selection. (M)
- A list keeps still while the mouse button is down on it, and then catches up. (M)

## 5. Performance budgets

Reference machine: the maintainer's MacBook Pro 14-inch (Mac15,6, Nov 2023): Apple M3 Pro, 11-core CPU (5 performance + 6 efficiency), 14-core GPU, 18 GB memory; about 1,000 processes running, release build.
`make bench` measures every automated row, once before each release, and exits non-zero if any budget is missed.
P5 is measured on back-to-back passes (warm caches); the cost of the app's real 1 s rhythm is covered by P3.

| ID | Metric | Budget | Measured with |
|---|---|---|---|
| P1 | Background (window closed, hotkey on): CPU | < 0.1 % average over 60 s | `top -l` on the TaskMan PID |
| P2 | Background: memory footprint | < 40 MB | `footprint` |
| P3 | Window open, 1 s sampling: CPU | < 3 %, median of 3 launches, each averaged over 60 s (6 launches near the budget) | CPU time used (`proc_pid_rusage`) |
| P4 | Window open: memory footprint | < 80 MB, median of P3's launches, read after each one's 60 s | `footprint` |
| P5 | One sampler pass (all processes + system) | < 5 ms p95 | `taskman-bench` (signposts) |
| P6 | Launch to first data rendered | < 400 ms | signpost `launch` → `firstData` |
| P7 | Hotkey to window visible | < 100 ms | signpost `hotkey` → `windowVisible` |
| P8 | Scrolling 1,000 rows during live updates | Instruments reports no hitches or hangs while scrolling for 30 seconds | Instruments, Hitches template (manual) |
| P9 | Memory each update leaves behind with the window open | < 3 objects per update, on the worst of the three pages that update | `heap`, over 900 updates made about 30 times as fast as usual |
| P10 | Release zip size | < 10 MB | CI artifact size |

P9 was a 24-hour soak with less than 2 MB of growth until 2026-12-28, when the maintainer dropped it: nobody should have to keep a Mac open for a day. TaskMan's leaks come with its updates, so making them faster shows the same in minutes. The leak found that day left about 25 objects (1 KB) behind with each update.

P2 was 35 MB until 2026-12-25, when the maintainer raised it to 40 MB: `main` was at 35.0 MB with the inspector and the added columns, and the two-line column headers brought it to 36.4 MB. Going lower would mean rebuilding the window each time it opens, which P7 leaves little time for.

P3 was 1.5 % until ticket 5, when the maintainer raised it to 2.5 %: on the reference machine, Activity Monitor updating every 1 s used 4.5 % CPU, and 8.4 % counting `sysmond`, the daemon that gathers its data (two 5-minute runs with the same `top` method, quiet machine).

It is 3 % since 2026-12-28 (the maintainer's decision): the same app used 2.57 % on a quiet Mac and 1.93 % with a core busy, doing the same work, so a good build could miss 2.5 % by chance. The highest of six launches that evening was 2.76 % (`docs/benchmarks.md`, "CPU % depends on how busy the Mac is").

P8 was "no frame > 16 ms" until 2026-12-28, when the maintainer changed it: a frame is worked on ahead of time, over several refreshes of the screen, so it can take longer than 16 ms and still be shown on time. In 30 s of scrolling, with frames of about 24 ms, none was late.

P6 was 300 ms until ticket 6, when the maintainer raised it to 350 ms (2026-12-20): `main` already measured 297.4 ms (99 % of the budget), and SPEC 4.0's window with the grouped Processes page measured 320.5 ms after the launch path was trimmed (the first sampler pass no longer waits for the main thread, the window kept at 900×600).
It is 400 ms since 2026-12-22 (the maintainer's decision): one version took about 296 ms with a processor core busy and 325–365 ms on a quiet Mac, so a good build could miss 350 ms by chance.

## 6. Accuracy budgets

| ID | Metric | Budget |
|---|---|---|
| A1 | Per-process memory vs Activity Monitor's Memory column (`ri_phys_footprint`), for processes owned by the current user | within 1 % |
| A2 | Per-process CPU % vs `top` over the same interval, for processes owned by the current user, on `top`'s scale (100 % per core: TaskMan's share of the machine times the number of logical cores) | within ±2 percentage points |
| A3 | Total CPU % vs `top` | within ±2 percentage points |
| A4 | P/E core count vs `sysctl hw.perflevel0.logicalcpu` / `hw.perflevel1.logicalcpu` | exact |
| A5 | Physical memory total vs `sysctl hw.memsize` | exact |

## 7. Comparison to publish

The README carries a table of P1–P4 and P6 for TaskMan, Activity Monitor and TMOG, measured the same way on the same machine, with the date and versions.

## 8. Definition of done (v1)

- Every criterion in section 4 passes its test or scripted check.
- `make test` and `make bench` pass on the reference machine. No budget in section 5 may be pending (`bench.json` lists a budget as pending while the app lacks what it measures); v1 cannot ship with one.
- The Instruments scroll check (P8) is recorded in `docs/checks.md`.
- Release `v1.0.0` is on GitHub with a zip, an appcast entry and a working `taskman` cask in the tap.
- README covers install (brew and zip), the Open Anyway step with a screenshot, the hotkey and the comparison table.

### First preview (0.1)

Before v1, a preview for other people to try (the maintainer's decision, 2026-12-21). It is ad-hoc signed like v1, and holds:
- the Processes and Details pages as built;
- End task and Force end (§4.5), without Run New Task, Restart and End Process Tree;
- the global hotkey and background mode (§4.6) and the menu-bar item (§4.7);
- the Performance page (§4.3), without Summary View;
- a zip on GitHub Releases and the cask, without Sparkle: updates come from `brew upgrade` or a new zip.

`make test` and `make bench` pass, with no budget pending. A page that is not built yet is left out of the sidebar. Everything else in section 4 follows for v1.

## 9. Later (v1.1+)

Developer ID and notarisation, official Homebrew cask, privileged helper for root processes, energy impact, temperatures, macOS 14/15 support.

Approved by the maintainer for v1.1 (2026-12-20), each with its own acceptance criteria and measurements before it is built:
- **Efficiency mode:** drop one of the user's own processes to background priority, marked with a leaf as in Windows 11, after measuring how far macOS honours it.
- **Open files and ports:** for the user's own processes, the files and network ports each one holds; and the reverse, which process has a given file or port open ("what is using port 3000?").
- **Properties:** an inspector for one process: path, arguments, parent, start time.
- **Services page:** running launchd jobs, without shelling out to `launchctl`, once a way to read them is found.
- **Sample process:** a few seconds of a hung app's call stacks, as Activity Monitor's Sample Process does.
- **Fewer details:** a compact window listing apps, with only End task, as Windows' "Fewer details".
- **Menu-bar stats:** live figures in the menu-bar item, opt-in, with their own background budget (P1 stays as it is with them off).

Ideas nobody has decided on yet are GitHub issues in the "Backlog" milestone. One moves into this file only when the maintainer approves it.

## Appendix A — Draft cask (`Casks/taskman.rb` in `Criseda/homebrew-tap`)

```ruby
cask "taskman" do
  version "1.0.0"
  sha256 "REPLACE_WITH_RELEASE_SHA256"

  url "https://github.com/Criseda/taskman-macos/releases/download/v#{version}/TaskMan-#{version}.zip"
  name "TaskMan"
  desc "Windows Task Manager-style system monitor"
  homepage "https://github.com/Criseda/taskman-macos"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates false
  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "TaskMan.app"

  zap trash: [
    "~/Library/Application Support/io.github.criseda.taskman",
    "~/Library/Caches/io.github.criseda.taskman",
    "~/Library/Preferences/io.github.criseda.taskman.plist",
    "~/Library/Saved Application State/io.github.criseda.taskman.savedState",
  ]

  caveats <<~EOS
    TaskMan is not notarized by Apple yet, so macOS blocks the first launch.
    To allow it, open TaskMan once, then choose Open Anyway in
    System Settings > Privacy & Security. Or run:
      xattr -dr com.apple.quarantine #{appdir}/TaskMan.app
  EOS
end
```
