<h1 align="center">
  TaskMan
  <br><br>
  <img src="docs/images/icon.png" width="144" alt="TaskMan's icon: a stepped graph on a blue grid">
  <br><br>
  <a href="https://github.com/Criseda/taskman-macos/releases/latest"><img src="https://img.shields.io/github/v/release/Criseda/taskman-macos?style=flat-square&label=release&color=2f6fe0" alt="Latest release"></a>
  <a href="https://github.com/Criseda/taskman-macos/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/Criseda/taskman-macos/ci.yml?branch=main&style=flat-square&label=tests" alt="Tests"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-2f6fe0?style=flat-square" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Apple%20Silicon-only-2f6fe0?style=flat-square" alt="Apple Silicon only">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-2f6fe0?style=flat-square" alt="License: GPL-3.0"></a>
</h1>

<p align="center">
  <b>Windows Task Manager, as a proper Mac app.</b><br>
  See which <i>app</i> is slowing your Mac down, not which of 1,000 processes.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#what-it-does">What it does</a> ·
  <a href="#build">Build</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/processes-dark.png">
    <img src="docs/images/processes-light.png" width="860" alt="The Processes page: apps with their helpers grouped underneath, and CPU, memory and disk shaded by load">
  </picture>
  <br>
  <sub>All pictures show sample data.</sub>
</p>

## Install

```sh
brew install --cask criseda/tap/taskman
```

Needs an Apple Silicon Mac with macOS 26 or later. You can also download
the zip from [Releases](https://github.com/Criseda/taskman-macos/releases/latest)
and move TaskMan to Applications.

> [!IMPORTANT]
> macOS blocks the first launch, because TaskMan is not notarised by
> Apple. Open it once, then go to **System Settings → Privacy & Security**
> and choose **Open Anyway**.

To update, run `brew upgrade --cask taskman` or download the new zip.

## What it does

TaskMan is an early preview: these parts work today.

### Processes

Each running app is one row, with its helper processes folded underneath.
CPU, memory and disk are shaded by load, so the heavy one stands out.

### Performance

The last 60 seconds of CPU (as a whole or per core), memory, each disk and
each network connection.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/performance-dark.png">
    <img src="docs/images/performance-light.png" width="860" alt="The Performance page: a graph of the last 60 seconds of CPU use, with the clock speeds and caches of the chip">
  </picture>
</p>

### Details

Every process, as a flat list or a tree.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/details-dark.png">
    <img src="docs/images/details-light.png" width="860" alt="The Details page as a tree: each process under its parent">
  </picture>
</p>

### Keys

| Keys | What they do |
|---|---|
| <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>Esc</kbd> | Open TaskMan from anywhere, once you turn it on |
| <kbd>⌘</kbd> <kbd>F</kbd> | Search by name, PID or bundle ID |
| <kbd>⌫</kbd> | End Task |
| <kbd>⌘</kbd> <kbd>⌫</kbd> | Force End |

With the hotkey on, TaskMan stays in the menu bar and measures nothing
while its window is closed.

### Limits and plans

TaskMan needs no administrator rights. Processes owned by other users
(root and system accounts) are listed, but macOS only gives their
per-process numbers to a privileged helper, planned for v1.1.

Planned for v1: a Startup apps page, Run New Task, End Process Tree, more
columns, and updates from inside the app. [SPEC.md](SPEC.md) has the
whole plan.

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
