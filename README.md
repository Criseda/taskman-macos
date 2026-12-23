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
  <b>A task manager for the Mac that works the way Windows users expect.</b><br>
  See which <i>app</i> is slowing your Mac down, not which of 1,000 processes.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#your-habits-still-work">Your habits still work</a> ·
  <a href="#not-yet">Not yet</a> ·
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

## Your habits still work

You know Task Manager. Your Mac came with something else. TaskMan is for
getting on with the job without learning a new tool first.

| On Windows, you… | In TaskMan |
|---|---|
| press <kbd>Ctrl</kbd> <kbd>Shift</kbd> <kbd>Esc</kbd> | Same keys, from any app, once you turn them on |
| look for the strongest colour | Same heat map, in your Mac's accent colour |
| press <kbd>Delete</kbd> to end a task | <kbd>⌫</kbd>, and it asks first |
| right-click → Go to details | Same |
| right-click → Open file location | Show in Finder |
| change the CPU graph to logical processors | Same |
| expect CPU to add up to 100 % | It does, however many cores you have |

Mac habits work too: <kbd>⌘</kbd> <kbd>F</kbd> searches,
<kbd>⌘</kbd> <kbd>1</kbd> to <kbd>⌘</kbd> <kbd>3</kbd> switch pages, and
<kbd>⌘</kbd> <kbd>⌫</kbd> is Force End.

## One app, one row

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/grouping-dark.svg">
    <img src="docs/images/grouping-light.svg" width="760" alt="Ten separate Safari processes on the left become one row on the right: Safari (10), 7.3 % CPU, 3.05 GB">
  </picture>
</p>

## And some extras

- 🌳 **A family tree.** See which process started which.
- 🏎️ **Your chip, core by core.** Performance and Efficiency cores, each
  with its own clock speed.
- 🛟 **A safety net.** About to end Terminal with your dev server running
  in it? TaskMan asks first.
- 😴 **Real rest.** Close the window and TaskMan stops measuring.

<table>
  <tr>
    <td width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/images/performance-dark.png">
        <img src="docs/images/performance-light.png" alt="The Performance page: a graph of the last 60 seconds of CPU use, with the clock speeds and caches of the chip">
      </picture>
    </td>
    <td width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/images/details-dark.png">
        <img src="docs/images/details-light.png" alt="The Details page as a tree: each process under its parent">
      </picture>
    </td>
  </tr>
  <tr>
    <td align="center"><b>Performance:</b> CPU, memory, disks and networks</td>
    <td align="center"><b>Details:</b> every process, as a list or a tree</td>
  </tr>
</table>

## Not yet

TaskMan is an early preview.

| Missing today | Planned for |
|---|---|
| Startup apps page | v1 |
| GPU and Network columns | v1, if macOS allows it without admin rights |
| Run New Task, End Process Tree | v1 |
| Updates from inside the app | v1 |
| Per-process numbers for root and system processes | v1.1: macOS only gives them to a privileged helper |

The whole plan is in [SPEC.md](SPEC.md).

## Budgets

A task manager should not be the task that needs managing. Every release
must stay under fixed limits on a reference Mac:

| | CPU | Memory |
|---|---|---|
| Window open | under 2.5 % | under 80 MB |
| In the background | under 0.1 % | under 35 MB |

All ten budgets are in [SPEC.md §5](SPEC.md#5-performance-budgets).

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

TaskMan is an independent project, not affiliated with or endorsed by
Microsoft. Windows is a trademark of the Microsoft group of companies.
