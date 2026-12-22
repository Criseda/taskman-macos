# Changelog

## Unreleased

Nothing released yet. Work towards v1.0.0 follows the tickets in
[AGENTS.md](AGENTS.md).

### Added

- A window laid out like Windows 11's Task Manager: pages in a sidebar (Processes, Performance, Details) with Settings
  at the bottom, the search in the middle of the toolbar, ⌘1–⌘3 and Ctrl+Tab between pages. The toolbar's sidebar
  button (or ⌃⌘S) shrinks the sidebar to icons, as in Windows 11; a narrow window does so by itself.
- VoiceOver reads every list: each cell, the totals in the column headers, and the Processes page's groups.
- Processes page: apps with their helpers grouped underneath, expanded and collapsed as in Finder's lists, then
  background processes and macOS, with CPU, memory, disk and process count. Cells are tinted in your accent colour,
  stronger the busier they are, and the column headers show the Mac's totals. Right-click for Go to Details, Show in
  Finder and Resource Values (values or percentages).
- App icons on both pages, as in Activity Monitor: every app macOS knows is running shows its icon, menu-bar apps
  and parts of macOS such as Control Center included.
- CPU is shown as a share of the whole Mac, as in Windows: one busy core of 11 reads about 9 %.
- View → Update Speed (High, Normal, Low, Paused) and Window → Always on Top, both kept after a relaunch.
- Type a name to jump to it in a list; ← and → collapse and expand groups.
- Process list (the Details page from ticket 6): every process with Name, PID, User, CPU %, Memory, Threads and disk read and write rates, updated
  every second and sortable by any column. Other users' processes show "—" where their numbers need the admin
  helper (v1.1).
- End Task and Force End, from the toolbar, a row's menu and the keys (⌫ and ⌘⌫). An app's helpers end with it, and
  TaskMan asks first when that would also end a program of yours, such as a dev server started in Terminal.
- Performance page: live graphs of the last 60 seconds for CPU, memory, each disk and each network connection. CPU shows
  the chip's name, the clock speed and caches of each core type, up time, and process and thread counts; right-click the
  graph for one graph per core. Disks show their name, type, capacity, free space and response time, and appear when you
  plug them in. Networks show their link speed and addresses. Memory shows its breakdown, pressure and swap.
- Ctrl+Shift+Esc opens TaskMan from any app, if you turn it on: TaskMan asks once, and Settings (⌘,) changes it. It then
  stays in the menu bar when you close its window, and measures nothing until you open it.
- Settings → Open at login.
- Search by name, PID or bundle ID as you type (⌘F).
- Tree view: View → Show Processes as Tree (⌥⌘T) nests each process under its parent, with the system's own triangles,
  keys (←, →; ⌥ for everything under a row) and VoiceOver levels.

### Fixed

- The first search no longer holds up the window while it opens every running app's bundle, and the Details page no
  longer waits for user names: both are read in the background.
- CPU and disk numbers appear together with memory: at launch, when the window is shown again, and when switching
  from Details to Processes, where CPU was blank for a second.
