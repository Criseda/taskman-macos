# Changelog

## Unreleased

- **Startup apps** page: the programs apps have installed for macOS to start by itself, one row per app, with a switch to
  turn them on or off, their publisher, when they run and the CPU and disk they have used since they started. Those for
  the whole Mac need an administrator's password; those off in System Settings can only be turned on there.
  It is ⌘3, so Details is now ⌘4.
- **More columns.** Details shows each process's Status: Running, Suspended or, for an app that leaves clicks unanswered,
  Not responding. Right-click the header for User, Threads, CPU time, Command line, Kind (Apple silicon or Intel),
  Publisher and Preventing sleep. The Processes page has that menu too, with Preventing sleep. User and Threads are
  hidden at first, so that the list fits the window. The Details page's column widths, order and sort start afresh once.
- **GPU and Network columns** on Processes and Details. Processes shows Network from the start, as Windows does; right-click
  the header for the others. Both cover every
  process, macOS's own included; Network leaves out traffic between programs on the same Mac.
- **GPU on the Performance page:** how busy the graphics processor is, how much of that is drawing, its clock speed and
  the memory it uses.
- **Inspector** (⌥⌘I, the button at the right end of the toolbar, or the View menu): a panel beside the lists with
  everything about the selected process, such as its full command line, its program and what started it.
  On a Force Touch trackpad, pressing a row harder opens it too, until the next ordinary click in the list.
- **Updates.** TaskMan looks for a new version once a day, when you open it, and shows a button in the toolbar and an
  entry in its menu-bar menu: one click installs it and opens TaskMan again. TaskMan → Check for Updates… looks at once and
  shows what is new. If you installed TaskMan with Homebrew, it gives you the command to run instead. Settings has a switch
  to turn the daily check off.
- **End Process Tree**, in a row's menu on the Details page: ends a process and everything it started, after asking.
- **Restart** in place of End Task and Force End for Finder, the Dock and the other macOS processes that start again by themselves.
- **Run New Task** (⌘N, and in the toolbar) opens an app, file or folder by name or path.
- **Summary View** on the Performance page (the button below the list, the View menu, or double-click the list): the window shrinks to the small graphs,
  and the same again brings it back.
- **Hold Ctrl** to keep the list still while you aim at a row, as in Windows. The graphs go on. The title says so meanwhile.
- **Refresh Now** (⌘R or F5, in the View menu) takes a sample at once, also while updates are paused.
- A click held for a moment no longer loses its selection to the next update: the list keeps still while the button is down.
- The totals on Processes are above the column names, as in Windows, so every column can be made much narrower.
- The sort arrow is to the left of the names above numbers, on Processes and Details, so sorting no longer moves the name.
- The sidebar shows the current page's name in bold, and no other, also when you change page with a key or a menu.
- Numbers and the names above them end on one line, further from the edge of their column.
- The header's right-click menu on Processes names the columns without their totals.
- End Task in the toolbar is no longer grey right after Go to Details.
- VoiceOver can turn the switches on the Startup apps page on and off.
- TaskMan's own memory no longer grows while its window stays open: rows changing places, opening a page, and changing
  between list and tree each cost it some every time.
- **Memory used** now matches Activity Monitor's. It was about 0.7 GB too low on an 18 GB Mac, as it left out the memory macOS
  sets aside at startup.

## 0.1.0

The first preview of TaskMan, a system monitor for macOS that works like Windows Task Manager.

- **Processes:** apps with their helpers grouped underneath, then background processes and macOS, with CPU, memory, disk
  and process count. Cells are tinted in your accent colour, stronger the busier they are, and the column headers show
  the Mac's totals. Right-click for Go to Details, Show in Finder and Resource Values (values or percentages).
- **Performance:** live graphs of the last 60 seconds for CPU, memory, each disk and each network connection. CPU shows
  the chip's name, the clock speed and caches of each core type, up time, and process and thread counts; right-click the
  graph for one graph per core. Disks appear when you plug them in.
- **Details:** every process with its PID, user, CPU, memory, threads and disk rates, sortable by any column, as a list or
  as a tree under each process's parent (⌥⌘T).
- **End Task and Force End:** from the toolbar, a row's menu and the keys (⌫ and ⌘⌫). An app's helpers end with it, and
  TaskMan asks first when that would also end a program of yours, such as a dev server started in Terminal.
- **Ctrl+Shift+Esc** opens TaskMan from any app, if you turn it on: TaskMan asks once, and Settings (⌘,) changes it. It
  then stays in the menu bar when you close its window, and measures nothing until you open it.
- **Keys:** ⌘1–⌘3 and Ctrl+Tab between pages, ⌘F to search by name, PID or bundle ID, type a name to jump to it, ← and →
  to close and open rows (with ⌥, everything under a row).
- Update Speed, Always on Top, Open at login, and VoiceOver on every list.

Good to know:

- TaskMan is not notarised by Apple, so macOS blocks the first launch. Open it once, then choose Open Anyway in System
  Settings → Privacy & Security.
- CPU is a share of the whole Mac, as in Windows: one busy core of 11 reads about 9 %.
- Processes of other users, such as macOS's own, show "—" on Details: macOS gives their numbers only to a privileged
  helper, planned for v1.1.
- It needs an Apple Silicon Mac with macOS 26 or later.
