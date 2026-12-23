# Phase 0 spikes: findings

Measured 2026-12-18 on an M3 Pro (5 P + 6 E cores), macOS 27.3, Xcode 27.3, Swift 6.4, about 970 processes.
This is the reference machine for budgets (SPEC.md §5).
Spike code lives in `spikes/` and is not part of the app.

## Summary

| # | Question | Answer | Effect on the plan |
|---|---|---|---|
| 1 | Can we read processes of other users without privileges? | Not per process. **Yes per coalition.** | Decided: "—" per process, coalitions on Apps group rows (D1). |
| 2 | Does one sampler pass fit P5 (< 5 ms)? | Back to back: **1.75 ms p50 / 2.8 ms p95**. At the real 1 Hz rhythm: **10.5 ms p50 / 11.1 ms p95**. | Decided: P5 on back-to-back passes (D2); 1 s cost goes to P3. |
| 3 | Can the window-closed footprint fit P2 (< 30 MB)? | SwiftUI lifecycle 36 MB, AppKit + SwiftUI content 30 MB, **AppKit only 22–23 MB**. | Decided: hybrid SwiftUI lifecycle, revised on 2026-12-20 to an AppKit shell (D3). |
| 4 | Does Sparkle 2 update an ad-hoc signed app? | **Yes** (Sparkle 2.11.0). Tampered archive is refused. | Plan unchanged. |
| 5 | Does `responsibility_get_pid_responsible_for_pid` work on macOS 26+? | **Yes**, for the user's own processes. | Decided: responsible PID → coalition → bundle path (D4). |
| – | Can cores be labelled P/E reliably? | **Yes**, I/O Registry `cluster-type` matches `hw.perflevel*`. | Plan unchanged. |

## 1. Processes of other users (root, `_windowserver`, …)

`spikes/access.swift`: of 970 processes, 341 (35 %) belong to other users. For those, every per-process call fails with EPERM:
`proc_pid_rusage`, `PROC_PIDTASKINFO`, `PROC_PIDTBSDINFO`, `KERN_PROCARGS2` and the responsibility call.
Only `PROC_PIDT_SHORTBSDINFO` (name, uid, ppid) and `proc_pidpath` work. `ps` and `top` get around this because they are setuid root.
These processes include the usual culprits: WindowServer, `kernel_task`, `mds_stores`, `logd`.

`spikes/coalition*.swift`: every process belongs to a **resource coalition**, which is roughly its launchd job, or its app for apps.
Without privileges we can read:

- a pid's coalition id: `proc_pidinfo(pid, 20 /* PROC_PIDCOALITIONINFO */)`, which works for all 341;
- a coalition's totals: `coalition_info_resource_usage(cid, buf, size)`. The struct is not in the SDK; offsets found by probing:
  word 3 = CPU time (Mach ticks), 6 = bytes read, 7 = bytes written, 40 = current physical footprint (bytes).

Check against `top`'s MEM for root daemons:

| Process | Coalition footprint | `top` MEM | Note |
|---|---|---|---|
| mds_stores | 87 MB | 87 MB | alone in its coalition: exact |
| logd | 14 MB | 14 MB | exact |
| opendirectoryd | 15 MB | 15 MB | exact |
| WindowServer | 702 MB | 655 MB | coalition has other live tasks |
| coreaudiod | 49 MB | 28 MB | coalition includes its driver helpers |

So for another user's process we get exact numbers when it is alone in its coalition, and a group total otherwise.
Thread counts stay unknown. CPU time in the coalition struct is in Mach ticks (×125/3 on Apple Silicon).
**Risk:** the offsets are undocumented. The sampler must check them at startup, against our own coalition, and fall back to "—" if they look wrong.

## 2. Sampler cost (P5) — `make bench`, `make bench-1hz`, `spikes/callcost.swift`

| Pass pattern | p50 | p95 |
|---|---|---|
| Back to back (`make bench`; before coalition reads were added to each pass) | 1.75 ms | 2.84 ms |
| 10 ms pause between passes | 5.2 ms | 7.1 ms |
| 1 s pause, as in the app (`make bench-1hz`) | 10.5 ms | 11.1 ms |

Thread QoS (utility to userInteractive) makes no difference. The extra time is cold caches and the clock ramping up after idle.
Cost per call at the 1 Hz rhythm:

| Call | µs per call | ms per pass |
|---|---|---|
| `proc_pid_rusage` v6 (own, 630) | 7.4 | 4.7 |
| `PROC_PIDTASKINFO` (threads, own) | 2.9 | 1.9 |
| `PROC_PIDT_SHORTBSDINFO` (all, 974) | 1.2 | 1.2 |
| coalition usage (287 coalitions) | 3.9 | 1.1 |
| `PROC_PIDCOALITIONINFO` (others, 344) | 1.4 | 0.5 |
| `proc_pidpath` (all; cached, new pids only) | 5.3 | 5.2 if uncached |

Nearly all the time is in the kernel, so Swift-side tuning won't fix it. Levers for Phase 1, estimated from the table:
read threads only while the Threads column is visible (−1.9 ms); skip `SHORTBSDINFO` for known own pids, using `ri_proc_start_abstime` to detect pid reuse (−0.8 ms);
on the Apps tab, read coalitions instead of every process (whole pass ≈ 3.7 ms).
Estimated Processes tab ≈ 6.5 ms and Apps tab ≈ 3.7 ms at 1 Hz. **Note for P3:** 10 ms of CPU each second is already 1 % CPU, two thirds of the 1.5 % budget.

## 3. Footprint with the window closed (P2) — `spikes/footprint/run.sh`

The test window has tabs and a 1,000-row `NSTableView`. Every variant also has a menu-bar item and a Carbon hotkey. Footprint measured with `footprint` 15 s after closing.

| Variant | Window open | Window closed |
|---|---|---|
| A: SwiftUI `App` lifecycle, `Window` scene | 36 MB | 36 MB |
| B: AppKit lifecycle, SwiftUI content in `NSHostingView`, window freed on close | 33 MB | 30 MB |
| B, AppKit-only content | 24 MB | 22–23 MB |
| Floor: menu-bar item and hotkey, no window ever | 14 MB | 13 MB |

With B closed, only 8.7 MB of heap is live (`heap`), but 19 MB of "Malloc Small" stays dirty. The rest is fragmentation. `malloc_zone_pressure_relief` does not return it.
Window-show time, which matters for P7 (< 100 ms), measured from "show" until the first frame is flushed:

| Content | Fresh process | Process that has shown it before |
|---|---|---|
| SwiftUI `TabView` + table | 177 ms | 125 ms |
| AppKit only | 102–112 ms | 68–78 ms |

Conclusion: only an AppKit window meets P2 and P7 together. Restarting the process on close would bring the footprint down to 13 MB, but then the hotkey would hit the fresh-process time and miss P7.

## 4. Sparkle with ad-hoc signing — `spikes/sparkle/run.sh`

Sparkle 2.11.0, v1 and v2 both signed with `codesign -s - --deep`, local HTTP appcast, EdDSA key made with `openssl`, so nothing goes into the keychain.

- v1 found, downloaded, verified and installed v2, then relaunched; v2 starts. The installed copy is still validly ad-hoc signed and **not quarantined**.
- Archive signed with a different payload: refused with `SUSparkleErrorDomain 3002` ("EdDSA signature does not match").
- `spctl --assess` rejects every ad-hoc app, as expected. That doesn't block launch once there is no quarantine flag.
- A Sparkle seed exported from `openssl` (`tail -c 32` of the DER key, base64) works with `sign_update --ed-key-file`.

## 5. Grouping — `spikes/grouping.swift`

The responsibility call and same-coalition membership agree for every running app: Finder 3/3, WhatsApp 7/7, Discord 15/15, Claude 13/13, Safari 16/16.
Parent-pid chains miss most helpers (Safari: 0 of 16), because XPC services are children of launchd.
The one difference is useful: Ghostty's `login` runs as root, so the responsibility call cannot see it, but it is in Ghostty's coalition.
Chrome and VS Code were not running; their fixtures will be recorded in Phase 1.

## 6. P/E core labels

`ioreg` `IOPlatformDevice` nodes carry `cluster-type` = `E`/`P` and `logical-cpu-id`: cpu0–5 are E, cpu6–10 are P.
That matches `hw.perflevel1.logicalcpu` = 6 (E) and `hw.perflevel0.logicalcpu` = 5 (P).
Phase 1 must still check that `logical-cpu-id` is the index `host_processor_info` uses.

## Decisions (maintainer, 2026-12-18)

- **D1 — other users' processes:** the Processes tab shows "—" with the tooltip "Needs admin helper (v1.1)". A1 and A2 cover only the current user's processes.
  On the Apps tab, group rows use coalition totals. A single-process row of another user shows its coalition's totals only while that coalition contains exactly that one process, re-checked every tick; otherwise it shows "—" (follow-up, same day). *(SPEC §2, §4.1, §4.2, §6 updated.)*
- **Reference machine:** MacBook Pro 14-inch (Mac15,6, Nov 2023), M3 Pro with 5 P + 6 E cores, 14-core GPU, 18 GB. It is the machine these spikes ran on. *(SPEC §5 updated.)*
- **D2 — P5:** measured on back-to-back passes; P3 covers the real 1 s rhythm. `make bench` enforces P5 that way; `make bench-1hz` shows the 1 s numbers. *(SPEC §5 updated.)*
- **D3 — window shell: AppKit shell not approved on 2026-12-18, adopted on 2026-12-20.** The first decision: use the SwiftUI `App` lifecycle with `@NSApplicationDelegateAdaptor` (window control, hotkey, activation policy) and `NSTableView` through `NSViewRepresentable`.
  Switch to an AppKit `NSWindow` shell only with measured P6/P7 misses, or a concrete window-reuse problem, in that hybrid.
  Revised by the maintainer on 2026-12-20 (ticket 6, PR #16): TaskMan is a plain AppKit application, and SwiftUI draws the sidebar and the pages inside its window. AGENTS.md ("App shell") describes the shell in use.
- **D4 — grouping:** responsible PID → resource coalition → bundle path. Private symbols are in `Sources/TaskManKit/PrivateAPI.swift`.
  Before relying on coalitions: `CoalitionTests` (no root needed; matches `top`), plus a manual Activity Monitor check (docs/checks.md).

## Follow-ups found while applying the decisions

- `CoalitionReader` checks the undocumented layout at startup. It compares the coalition's memory with the sum of its member processes, or with a lower bound when some member belongs to another user, as with apps started from a terminal.
  Run as a launchd job (its own coalition), the check accepted the right offset 3 times out of 3 and rejected wrong offsets 33, 15 and 41. Under `swift test` only the weaker lower-bound check runs: the test runner shares the terminal's coalition, which includes the root `login`. `CoalitionTests` "matches top's MEM" catches a wrong offset there: with offset 33, 9 of 10 daemons failed.
- A coalition's CPU total trails its live tasks' own counters by a few milliseconds (seen in a fresh launchd job: 492,911 vs 536,527 ticks). Phase 1: measure whether Apps-tab group CPU % from coalition deltas is steady enough second to second.
  Measured in ticket 2 (2026-12-18, macOS 27.3): for every coalition whose members all belong to the current user, coalition CPU % against the sum of its members' own CPU %, per 1 s tick over 10 ticks.
  Of 45 coalition-ticks above 1 %, the difference was 0.002 points p50, 0.07 p95 and 0.47 at most (the coalition slightly lower). Steady enough: group rows can use coalition deltas.
