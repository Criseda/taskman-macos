# TaskMan

[![CI](https://github.com/Criseda/taskman-macos/actions/workflows/ci.yml/badge.svg)](https://github.com/Criseda/taskman-macos/actions/workflows/ci.yml)
![macOS](https://img.shields.io/badge/macOS-26%2B-blue)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-lightgrey?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6-orange?logo=swift)
![Status](https://img.shields.io/badge/Status-pre--release-yellow)
![License](https://img.shields.io/badge/License-GNU%20GPL--3.0-green)

A fast, open-source system monitor for macOS that works like Windows
Task Manager. It answers "which **app** is slowing my Mac down?" rather
than "which of 1,000 processes", and it aims to be measurably lighter
than Activity Monitor.

**Not released yet.** v1 is being built in the open; [SPEC.md](SPEC.md)
says what it will do and the budgets it has to meet.

## Planned for v1

The pages, keys and cues of Windows Task Manager, drawn as a Mac app:

- **Processes**: running apps with their helper and XPC processes folded
  underneath, with CPU, memory, disk and process count, shaded by load.
- **Performance**: CPU per core (labelled P or E), memory and memory
  pressure, disk and network, with 60 seconds of history.
- **Startup apps**: launch agents and daemons, read-only.
- **Details**: every process, as a flat list or a tree, searchable by
  name, PID or bundle ID.
- **End task** and **Force end**, from the toolbar, context menu, Delete
  and ⌘⌫; Ctrl+Tab between pages.
- **Run new task**, **End process tree**, **Restart** for Finder and Dock,
  and columns for what keeps the Mac awake, Rosetta apps and unsigned code.
- **Ctrl+Shift+Esc** to open it from anywhere (opt-in). With the window
  closed it does no sampling at all.

TaskMan needs no administrator rights. Processes owned by other users
(root and system accounts) are listed, but macOS only gives their
per-process numbers to a privileged helper, planned for v1.1.

## Budgets

Every release is measured against fixed budgets on a reference machine,
for example under 2.5 % CPU with the window open and under 0.1 % in the
background. The full list is in [SPEC.md §5](SPEC.md#5-performance-budgets);
the v1 README will compare the results with Activity Monitor.

## Build

Requires Xcode 26 or later on an Apple Silicon Mac.

```sh
make run          # build the app and open it (Processes and Details work so far)
make test         # unit tests
make lint         # formatting check (make format fixes it)
make bench        # the performance budgets (SPEC.md §5); writes bench.json, about 5 minutes
make bench-1hz    # sampler passes at the app's 1 s rhythm, for information
```

Or open `TaskMan.xcodeproj` in Xcode and Run. See [AGENTS.md](AGENTS.md)
for the architecture, conventions and build order, and
[docs/spikes.md](docs/spikes.md) for the measurements behind them.

## License

GNU GPL-3.0, see [LICENSE](LICENSE).
