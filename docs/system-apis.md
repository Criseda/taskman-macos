# System API notes

Read this before changing `TaskManKit`: what macOS's calls really return, what they cost, and the rules built on that.
Measured on the reference machine (SPEC.md §5). `docs/spikes.md` has the first measurements.

- **Process list:** `proc_listallpids`, then `proc_pidinfo(PROC_PIDT_SHORTBSDINFO)` for uid, ppid and name, which works for every pid.
  For the current user's processes, add `proc_pid_rusage(RUSAGE_INFO_V2)`, which has every field TaskMan uses (`ProcessSamplerTests` fails if one goes missing or differs from V6): from V4 on, the kernel also reads instruction and cycle counters (5.5 ms instead of 3.4 ms for 620 processes, at one pass a second).
  Count threads with `PROC_PIDLISTTHREADS` (1.7 ms), not `PROC_PIDTASKINFO` (2.8 ms, which adds up every thread's times), and only while the Threads column is shown.
  Static data (user, parent, name, path, coalition, responsible pid) is cached by pid, checked against the start time from `proc_pid_rusage`, and re-read a tenth at a time each pass (`ProcessSampler`).
  For **every** process of another user (about 35 %: root, `_windowserver`, …), all of these except `SHORTBSDINFO` and `proc_pidpath` fail with `EPERM` (docs/spikes.md §1). Show what's available, never crash.
- **Command lines:** `sysctl(KERN_PROCARGS2)` gives them for the current user's processes only (479 of 479; all 309 of other users failed with `EINVAL`; 2026-12-23, macOS 27.3). One pass over the 479 takes about 2.6 ms, half of P5's budget, so read each once and keep it, not on every pass; `exec` changes it but keeps the start time.
  The buffer holds the argument count, the executable's path, the arguments and then the environment: stop after the count, because the environment often holds secrets.
- **CPU time units:** on Apple Silicon, `ri_user_time` and `ri_system_time` are in **Mach absolute time ticks**, not nanoseconds. Convert with `mach_timebase_info`; on M-series it is 125/3 (`Util/MachTime.swift`). Getting this wrong makes CPU % roughly 40× too low.
- **Per-process memory:** use `ri_phys_footprint`. That's what Activity Monitor's Memory column shows (A1).
- **Resource coalitions:** `proc_pidinfo(pid, 20 /* PROC_PIDCOALITIONINFO */)` gives any pid's coalition id without privileges. `coalition_info_resource_usage` gives that coalition's totals.
  The struct is undocumented. Word offsets: 3 = CPU (Mach ticks), 6 = bytes read, 7 = bytes written, 40 = current footprint.
  `CoalitionReader` checks the layout at startup and turns coalition totals off if the check fails. CPU and disk include tasks that have exited, and CPU trails live tasks by a few ms.
- **Private symbols:** declared only in `PrivateAPI.swift`, resolved at run time with `dlsym(RTLD_DEFAULT, …)` and cast to `@convention(c)` function types. Never use `@_silgen_name`.
  A symbol missing from a future macOS must disable only the feature that depends on it, never the app or the rest of the sampler.
  `PrivateAPITests` checks that every symbol resolves on the reference machine; add each new symbol to `PrivateAPI.allSymbols`.
- **Per-core load:** `host_processor_info(PROCESSOR_CPU_LOAD_INFO)`; compute deltas between ticks. Remember to `vm_deallocate` the returned array. The tick counters are 32-bit and wrap: subtract with `&-`.
  Total CPU % is busy (user + system + nice) ticks over all ticks across all cores, 0–100, as `top`'s "CPU usage" line (A3).
- **Core types:** `CPU.info()` reads names, counts and caches from `sysctl hw.perflevelN.*`, `hw.nperflevels` levels, fastest first. M1 to M4 have "Performance" and "Efficiency", M5 "Super" and "Efficiency", M5 Pro and Max "Super" and "Performance", M6 all three. Never assume that level 0 is P and level 1 is E, and never keep a list of chips: a type with an unknown name is not shown.
  The IORegistry `IODeviceTree:/cpus` nodes carry `cluster-type` (`E`; `P`, the fastest type, so super on M5 and later; `M`, the performance cores beside super ones) and `logical-cpu-id`. On the M3 Pro, cpu0–5 are E and cpu6–10 are P.
  `logical-cpu-id` is the `host_processor_info` index: background-QoS load, which runs only on E cores, lands on indexes 0–5 (`LoadTests`). If the registry disagrees with `hw.perflevel*`, cores are shown unlabelled, never mislabelled.
- **Clock speeds:** `ClockReader` takes the time each core spent at each speed from `libIOReport` (private, no privileges; `PrivateAPI.IOReport`) and the speeds from the power manager's `voltage-states…-sram` tables in the I/O Registry: hertz on M1 to M3, kilohertz later. About 1 ms a pass, so only while the Performance page is shown (`SamplingNeeds.devices`).
  A core type whose number of speeds differs from its table's shows no speed. The speed is the one macOS asks for: a chip slowing down against heat may run below it (macmon issue 78). Checked on an M3 Pro only; the M4 to M6 layouts come from macmon's source.
  The system level cache (what other makers call L3) is not reported by macOS and published sizes disagree, so it is not shown.
- **Memory breakdown and pressure:** `host_statistics64(HOST_VM_INFO64)` and `sysctl kern.memorystatus_vm_pressure_level` (1 normal, 2 warning, 4 critical). Pages are `host_page_size` (16 KiB).
  As Activity Monitor splits it: App = internal − purgeable pages, Wired = wired, Compressed = compressor pages, Cached = external + purgeable; Used = App + Wired + Compressed; total = `hw.memsize` (A5).
- **Disk totals:** IOKit `IOBlockStorageDriver` → `Statistics` (bytes read/written); compute deltas per driver, counting only drivers present in both ticks.
  Leave out disk images (their block storage device's `Physical Interconnect` is `Virtual Interface`): their I/O also reaches the disk holding the image file.
  `Total Time (Read)` and `(Write)` add up overlapping operations (7 s in one second at 8 reads at once): good for the time one operation takes, useless as "active time".
- **Disk names:** `DiskInfoReader` reads model, type and size from the driver's parent and child in the I/O Registry, and volumes from `getfsstat(MNT_NOWAIT)`, which cannot hang on a disk that does not answer. The volumes of one APFS container share their free space.
- **Network totals:** physical interfaces are those with an `IONetworkInterface` in the I/O Registry; that leaves out loopback, `utun` (VPN traffic also crosses Wi-Fi), bridges and AWDL.
  Read names and counters with `sysctl(IFMIB_IFDATA)` per interface index up to `IFMIB_IFCOUNT` (what `netstat -b` shows). Not `NET_RT_IFLIST2`: its counters wrap at 32 bits on macOS 27.3, like `getifaddrs`'s, and it costs about 80 µs a call.
- **App grouping (SPEC 4.1, decision D4):** in order:
  1. Responsible PID, from `responsibility_get_pid_responsible_for_pid`; current user's processes only.
  2. Resource coalition, which also catches root-owned helpers such as a terminal's `login`.
  3. Executable path inside a `.app` bundle.

  Don't walk parent PIDs: XPC services are children of launchd, so the parent chain found 0 of Safari's 16 helpers.
  Map to apps with `NSWorkspace.shared.runningApplications`; do the AppKit part in the app target and pass the mapping into Kit.
  Read that list on the main thread only, whatever its header says: a background read while an app starts or quits crashes (reproduced 2026-12-22, macOS 27.3). The `NSRunningApplication`s in it may be read anywhere.
  `Grouping` (`Sources/TaskManKit/Grouping`) takes the processes and a `[RunningApp]` list and places each process by the first step that matches. Its rules beyond the three steps:
  - **Apps:** the Apps section lists apps with a Dock icon (`activationPolicy == .regular`), as `taskman-bench`'s `regularApps()` reads them. Menu-bar apps fall to "Background processes", with their helpers.
  - **Shared coalitions:** an app started from a terminal shares the terminal's coalition. The coalition step gives it to the app with the lowest pid (the terminal, which made the coalition); each app still leads its own group.
  - **No app:** grouped by resource coalition (each launchd job is one), led by the lowest pid. The group is in "macOS" when its leader's executable is under `/System`, `/usr` (not `/usr/local`), `/bin`, `/sbin` or `/Library/Apple`, or has no path (`kernel_task`); otherwise in "Background processes".
  - **Cost:** about 0.3 ms for 964 processes (release build, M3 Pro), so the Processes page regroups only when the pids or the apps change.
  - **Fixtures:** `taskman-bench fixture <app>...` records one from the running system (home paths anonymised); review its `expected` groups before committing it. `taskman-bench groups <app>` shows each member and the step that placed it.
- **Ending tasks:** apps via `NSRunningApplication.terminate()` / `forceTerminate()`; other processes via `kill(pid, SIGTERM)` / `SIGKILL`. Treat `EPERM` as "not supported yet" (SPEC 4.5).
  `TaskEnder` (`Sources/TaskManKit/Control`) is the only code that ends anything; the app target passes in the `NSRunningApplication` calls. Its rules:
  - **Same process:** just before each process is ended, its pid must still have the start time the list showed. Take the `EndRequest` when the user picks the command, so the sheet names what is ended.
  - **Is it gone?** Ask `PROC_PIDT_SHORTBSDINFO`. After a process exits, `proc_pid_rusage` and `kill(pid, 0)` still succeed, with the same start time, until its parent collects the exit status (probed 2026-12-21, macOS 27.3). `exec` keeps the start time.
  - **Apps:** End task asks the app to quit, waits up to 5 s, and ends the rest of the group only once the app has gone (after 1 s for helpers to leave by themselves). An app that stays, for example to ask about unsaved work, keeps its helpers. Force end does not wait.
  - **Other programs in a group:** `OtherPrograms` finds what is not the app's own, by whether it has a controlling terminal (`e_tdev` of `PROC_PIDTBSDINFO`, read when the command is picked, not by the sampler), then by path. Paths alone would make Chrome ask every time: `GoogleUpdater` runs from the home folder. In doubt it asks: also for a process without a path (its executable was deleted), and for one that shares the leader's executable but was not started by it (two `node` servers). `taskman-bench groups <app>` prints what End task would ask about.
  - **Never in a group:** `kernel_task`, `launchd` and TaskMan. If a group's leader belongs to another user, nothing in the group is ended, also once that leader has exited.
  - **Restart:** `RestartedAgents` reads which programs launchd starts again from the plists in `/System/Library/LaunchAgents` (`KeepAlive` true, or `SuccessfulExit` false), once, after the first frame. Restart takes the place of End task and Force end (such a process always comes back), and ends only that process, with SIGTERM, then SIGKILL after 5 s, and never a quit request: Finder asked to quit exits successfully, and launchd leaves it closed. launchd starts a job again within 0.1 s, but holds back one with `KeepAlive` true that ran for less than 10 s (7.9 s measured 2026-12-23, macOS 27.3), so `TaskEnder.notRestarted` waits 12 s before it says so; a quit of TaskMan does not wait for that.
  - **End Process Tree** walks parent pids in the snapshot (`EndRequest.trees`). Everything ends together, because an interactive shell ignores SIGTERM and would keep its children, except that what an app started, anywhere in the tree, waits until that app has quit. Apps are the ones in `runningApplications`, not told by path: a helper or tool inside a bundle is none. Not offered where Restart shows; Finder selected beside other rows is restarted.
  - **An app's main process**, as a row inside its expanded group, stands for the whole app (`EndRequest.row`).
  - **Quitting:** TaskMan quits only once running commands are done (`applicationShouldTerminate`), and never calls `NSApp.terminate` from a main-actor task: a waiting quit would block the tasks it waits for.
- **Hotkey:** Carbon `RegisterEventHotKey`, `kVK_Escape` (0x35) with `controlKey | shiftKey`. Needs no Accessibility permission. When the last window closes and the hotkey is on, the app delegate switches to `NSApp.setActivationPolicy(.accessory)`.
  When another app holds the keys exclusively, a shared registration returns `noErr` but is never called, so `HotKey` first tries an exclusive one, which is refused (`eventHotKeyExistsErr`), and lets it go again.
  A process that posts a key event (`taskman-bench post-hotkey`) must stay alive for a moment: events of one that exits at once never arrive.
- **Space-saving malloc:** `Info.plist` sets `MallocSpaceEfficient=1` through `LSEnvironment`. Three alternating launches a side (2026-12-22, macOS 27.3): 31.2–31.6 MiB against 42.5 MiB with the window closed, 1.79–1.90 % CPU against 1.62–1.70 %, launch and hotkey times within their spread.
  Apple does not document the variable, and only launches through Launch Services get it: an executable started directly from a shell uses more memory.
- **Startup list:** read plists from the three launchd folders with `PropertyListSerialization`. Don't shell out to read: `launchctl` and `sfltool` have no fixed output format, and `sfltool` needs admin.
  - On or off: `/var/db/com.apple.xpc.launchd/disabled.<uid>.plist` (agents) and `disabled.plist` (daemons), by label, true for off. Anyone may read them. A label that is missing goes by the plist's own `Disabled`.
  - Loaded, and the pid: `SMCopyAllJobDictionaries`, about 16 ms for both domains, no admin. Deprecated since 10.10 without a replacement. An item that is not off but not loaded is usually off in System Settings: that list (`/var/db/com.apple.backgroundtaskmanagement`) needs admin.
    The reverse happens too: watchman was off in System Settings and loaded all the same, by its own app (2026-12-24). So loaded does not prove that it starts at the next login, and the page says so.
  - Use: each launchd job has a coalition of its own, so `CoalitionReader` gives its CPU and disk, those of root's jobs and of processes that have ended included.
- **Startup switch:** `launchctl enable` and `disable` are the only way to change other apps' items, and the only use of `launchctl` allowed (the maintainer's decision, 2026-12-24). `gui/<uid>/<label>` needs no admin, `system/<label>` does.
  Checked with a throwaway agent (macOS 27.3): `disable` leaves a running job alone and makes the next `bootstrap` fail with error 5; `enable` and `bootstrap` start it. When `bootstrap` fails and `print` finds no job, the switch undoes the `enable`.
  For root, `osascript` runs one shell command with administrator privileges: quote every label and path (`StartupSwitch.quoted`), as anything may be in a plist.
- **Startup plists:** a plist without a label or a program starts nothing (Google's updater leaves empty ones) and is left out. `ProgramArguments` can hold secrets: only the first, the program, is kept.
- **Publisher:** from the code signature, with Security, and only if it meets `anchor apple generic`: anyone can make a certificate that names Microsoft. Skipping the check of the program's own bytes keeps it to 5–70 ms a program, 370 ms for the slowest (2026-12-23, macOS 27.3), so it runs in the background.
- **Homebrew detection:** check whether `/opt/homebrew/Caskroom/taskman` exists.
