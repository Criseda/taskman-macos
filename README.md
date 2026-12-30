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
  <a href="#how-light-is-it">How light is it?</a> ·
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
>
> <img src="docs/images/open-anyway.png" width="488" alt="Privacy & Security in System Settings: “TaskMan.app” was blocked to protect your Mac, with the button Open Anyway">

TaskMan looks for a new version once a day, when you open it. If you
downloaded the zip, one click installs it. If you used Homebrew, run
`brew upgrade --cask taskman`.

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
| hold <kbd>Ctrl</kbd> to keep the list still | Same |
| turn off what starts with the computer | The Startup apps page |
| use Run new task | <kbd>⌘</kbd> <kbd>N</kbd>, or the button in the toolbar |
| restart Explorer | Restart, on Finder and the Dock |
| change the CPU graph to logical processors | Same |
| expect CPU to add up to 100 % | It does, however many cores you have |

Mac habits work too: <kbd>⌘</kbd> <kbd>F</kbd> searches,
<kbd>⌘</kbd> <kbd>1</kbd> to <kbd>⌘</kbd> <kbd>4</kbd> switch pages, and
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
- 🔍 **Everything about one process.** Its full command line, its program
  and what started it, in a panel beside the list
  (<kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>I</kbd>).
- 🏎️ **Your chip, core by core.** Performance and Efficiency cores, each
  with its own clock speed, and the GPU.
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
    <td align="center"><b>Performance:</b> CPU, memory, disks, networks and the GPU</td>
    <td align="center"><b>Details:</b> every process, as a list or a tree</td>
  </tr>
</table>

## How light is it?

A task manager should not be the task that needs managing. All three apps
below list every process and update once a second:

| | TaskMan | Activity Monitor | TMOG |
|---|--:|--:|--:|
| CPU, window open | **2.6 %** | 9.0 % | 8.9 % |
| CPU, window closed | **0.0 %** | 6.9 % | 13.6 % |
| Memory, window open | **36 MB** | 191 MB | 91 MB |
| Memory, window closed | **34 MB** | 86 MB | 101 MB |
| From opening it to seeing the list | **0.40 s** | 0.60 s | 0.97 s |

<sub>Measured on 28 December 2026 on a MacBook Pro with M3 Pro and macOS 27.3,
with about 800 processes running: TaskMan before v1 (`7803fff`), Activity
Monitor 10.14 and [TMOG](https://tmog.org/) 1.1.0. 100 % is one CPU core.
Activity Monitor's CPU includes `sysmond`, the part of macOS that collects its
data (4.0 %). As installed, the other two update at another pace: Activity
Monitor every 5 seconds (3.0 % and 84 MB with the window open), TMOG twice a
second and with graphs (34.8 % and 257 MB).
[How it is measured](docs/benchmarks.md#comparison-with-other-apps).</sub>

Every release must also stay under
[fixed limits](SPEC.md#5-performance-budgets) on that Mac.

## Not yet

| Missing today | Why |
|---|---|
| CPU, memory and disk for each root or system process | macOS only gives them to a privileged helper, planned for v1.1. GPU and Network cover every process |
| Ending root's processes | Needs the same helper |

The whole plan is in [SPEC.md](SPEC.md).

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
