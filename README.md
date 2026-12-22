<img src="docs/images/icon.png" width="128" align="right" alt="TaskMan's icon: a stepped graph on a blue grid">

# TaskMan

[![CI](https://github.com/Criseda/taskman-macos/actions/workflows/ci.yml/badge.svg)](https://github.com/Criseda/taskman-macos/actions/workflows/ci.yml)
![macOS](https://img.shields.io/badge/macOS-26%2B-blue)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-lightgrey?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6-orange?logo=swift)
![Status](https://img.shields.io/badge/Status-0.1%20preview-yellow)
![License](https://img.shields.io/badge/License-GNU%20GPL--3.0-green)

A fast, open-source system monitor for macOS that works like Windows
Task Manager. It answers "which **app** is slowing my Mac down?" rather
than "which of 1,000 processes".

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/processes-dark.png">
  <img src="docs/images/processes-light.png" alt="The Processes page: apps with their helpers grouped underneath, and CPU, memory and disk shaded by load">
</picture>

<sub>The pictures show sample data.</sub>

## Install

Needs an Apple Silicon Mac with macOS 26 or later.

```sh
brew install --cask criseda/tap/taskman
```

Or download the zip from [Releases](https://github.com/Criseda/taskman-macos/releases)
and move TaskMan to Applications.

**The first time you open it**, macOS blocks TaskMan, because it is not
notarised by Apple. Open it once, then go to System Settings → Privacy &
Security and choose **Open Anyway**. To update, run `brew upgrade` or
download the new zip.

## What it does

This is an early preview. The pages, keys and cues of Windows Task
Manager, drawn as a Mac app:

- **Processes**: running apps with their helper and XPC processes folded
  underneath, with CPU, memory, disk and process count, shaded by load.
- **Performance**: 60 seconds of history for CPU (as a whole or per core),
  memory, each disk and each network connection.
- **Details**: every process, as a flat list or a tree.
- **End Task** and **Force End**, from the toolbar, a row's menu, ⌫ and ⌘⌫.
- **Search** by name, PID or bundle ID (⌘F).
- **Ctrl+Shift+Esc** opens it from anywhere, if you turn it on. TaskMan then
  stays in the menu bar, and measures nothing while its window is closed.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/performance-dark.png">
  <img src="docs/images/performance-light.png" alt="The Performance page: a graph of the last 60 seconds of CPU use, with the clock speeds and caches of the chip">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/details-dark.png">
  <img src="docs/images/details-light.png" alt="The Details page as a tree: each process under its parent">
</picture>

Planned for v1: a Startup apps page, Run New Task, End Process Tree, more
columns, and updates from inside the app. [SPEC.md](SPEC.md) has the
whole plan.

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
make run          # build the app and open it
make test         # unit tests
make lint         # formatting check (make format fixes it)
make bench        # the performance budgets (SPEC.md §5); about 6 minutes, before each release
make bench-1hz    # sampler passes at the app's 1 s rhythm, for information
```

Or open `TaskMan.xcodeproj` in Xcode and Run. See [AGENTS.md](AGENTS.md)
for the architecture, conventions and build order, and
[docs/spikes.md](docs/spikes.md) for the measurements behind them.

## License

GNU GPL-3.0, see [LICENSE](LICENSE).
