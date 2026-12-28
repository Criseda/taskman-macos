// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Observation
import Synchronization
import TaskManKit

/// The one model the UI observes (AGENTS.md "Architecture rules"): it swaps in the sampler's snapshot once per
/// tick, and views read what they need from it. No per-row publishers.
///
/// Sampling runs only while the window can be seen (`setVisible`) and the update speed is not Paused: with the
/// window closed, minimised or covered, nothing samples.
@MainActor
@Observable
final class LiveModel {
    private var published: Snapshot?
    /// The apps that get their own group on the Processes page (`activationPolicy == .regular`, as
    /// docs/system-apis.md "App grouping" says). Nil until the first read, which runs off the main thread while the sampler takes its
    /// first pass: on the main thread it took 6–9 ms of the first frame (budget P6).
    private(set) var apps: [RunningApp]?
    /// The Performance page's last 60 s. Kept on every page, so its graphs are full when it opens.
    private(set) var history = PerformanceHistory()
    /// View → Update Speed (SPEC 4.0), kept after a relaunch.
    private(set) var speed: UpdateSpeed

    @ObservationIgnored private let sampler: Sampler
    @ObservationIgnored private let latest = LatestSnapshot()
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Counts started tasks, so a task that ends on its own clears only its own state.
    @ObservationIgnored private var generation = 0
    private(set) var visible = true
    /// True until a snapshot with everything the page shows arrives: Paused samples until then.
    @ObservationIgnored private var awaitingData = true
    /// When the first snapshot with everything the page shows was taken; `.max` until it arrives. While the user holds
    /// Ctrl a list keeps the snapshot it has only from here on: before, it may lack a column's data.
    @ObservationIgnored private(set) var completeSince: UInt64 = .max
    /// Refresh Now while Paused: the graphs take that sample too, and it is read for every page.
    @ObservationIgnored private var refreshing = false
    /// The published snapshot has everything but the Network figures, which take `nettop` a second or two. While Paused
    /// they are added to it, and nothing else in it changes.
    @ObservationIgnored private var lacksNetwork = false
    /// What the visible page shows, so the sampler reads nothing else.
    @ObservationIgnored private var needs: SamplingNeeds
    /// What the shown columns of each list need; the lists report it when they open.
    @ObservationIgnored private var details: [Page: ProcessDetails] = [
        .processes: LiveModel.savedDetails(.processes) ?? LiveModel.initialDetails(GroupColumn.self),
        .details: LiveModel.savedDetails(.details) ?? LiveModel.initialDetails(ProcessColumn.self),
    ]
    /// The last change of settings sent to the sampler. Each waits for the one before, so they arrive in order;
    /// they run off the main actor, so none waits for the main thread.
    @ObservationIgnored private var samplerUpdate: Task<Void, Never>?
    @ObservationIgnored private var appsObservation: NSKeyValueObservation?
    /// Reads of the running apps started, and the newest one published.
    @ObservationIgnored private var appReads = 0
    @ObservationIgnored private var appsPublished = 0

    init(page: Page) {
        let speed =
            UpdateSpeed(rawValue: UserDefaults.standard.string(forKey: UpdateSpeed.defaultsKey) ?? "") ?? .normal
        self.speed = speed
        needs = page.needs(details: details[page] ?? [])
        // The first settings go in with the sampler: a task sending them would wait for the main thread, busy
        // building the window, and the first pass with it (about 150 ms of budget P6, 2026-12-20).
        sampler = Sampler(interval: BenchMode.interval ?? speed.interval ?? .seconds(1), needs: needs)
        readApps()
        // Every registered app, menu-bar and background ones included: the launch and quit notifications cover
        // only apps with a Dock icon, and the icons (`ProcessIcons`) need the others too.
        appsObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.readApps() }
        }
    }

    /// What the list's columns needed when it last reported them, so that Refresh Now reads it for a page not opened yet.
    private static func savedDetails(_ page: Page) -> ProcessDetails? {
        (UserDefaults.standard.object(forKey: detailsKey(page)) as? Int).map(ProcessDetails.init(rawValue:))
    }

    private static func detailsKey(_ page: Page) -> String { "\(page.rawValue).columnsNeed" }

    /// Before a list has ever reported its columns: those it shows at first.
    private static func initialDetails<Column: TaskColumn>(_: Column.Type) -> ProcessDetails {
        Column.allCases.reduce(into: []) { if !$1.startsHidden { $0.formUnion($1.details) } }
    }

    /// The newest snapshot. Before the first one reaches the main actor it is read from the sampling task's slot:
    /// at launch the main thread is busy until the window's first frame, so the hand-over came about 25 ms after
    /// it, and the first frame showed no data (budget P6).
    var snapshot: Snapshot? { published ?? latest.value.withLock { $0 } }

    /// Reads only what `page` shows: of what only some columns need, that of the shown ones (`details`).
    ///
    /// A page that shows more than the one before (processes after Performance, a column's data, clock speeds on
    /// Performance) would
    /// otherwise wait for the next tick for it, up to 4 s at Low. So sampling starts again right away; meanwhile the
    /// page shows the snapshot it has, unless that one has no processes to list.
    ///
    /// Paused holds the numbers across pages: a snapshot with processes is never replaced, nor any by Performance, and
    /// such columns and the clock speeds stay blank if they were not read. Only without one does Paused sample, once, as at launch.
    func show(_ page: Page, details: ProcessDetails? = nil) {
        if let details, details != self.details[page] || Self.savedDetails(page) == nil {
            self.details[page] = details
            UserDefaults.standard.set(details.rawValue, forKey: Self.detailsKey(page))
        }
        let needs = page.needs(details: self.details[page] ?? [])
        guard needs != self.needs else { return }
        let gainsProcesses = needs.processes && !self.needs.processes
        let gainsDetails = !needs.details.isSubset(of: self.needs.details)
        // Speeds and rates need two readings.
        let gainsDevices = needs.devices && !self.needs.devices
        self.needs = needs
        sendNeeds()
        guard gainsProcesses || gainsDetails || gainsDevices else { return }
        if speed == .paused {
            let holds = gainsProcesses || gainsDetails ? snapshot?.processes.isEmpty == false : snapshot != nil
            if holds { return }
        }
        stop()
        awaitingData = true
        lacksNetwork = false
        if gainsProcesses {
            published = nil
            latest.value.withLock { $0 = nil }
        }
        update()
    }

    /// Everything about one process, read in the background (the inspector).
    func inspect(_ process: ProcessSample) async -> ProcessSample? { await sampler.inspect(process) }

    func setSpeed(_ speed: UpdateSpeed) {
        guard speed != self.speed else { return }
        self.speed = speed
        UserDefaults.standard.set(speed.rawValue, forKey: UpdateSpeed.defaultsKey)
        if let interval = speed.interval { configureSampler { await $0.setInterval(interval) } }
        update()
    }

    /// View → Refresh Now (SPEC 4.0): one sample at once. While Paused, sampling runs until it has that one, and it is read
    /// for every page: Paused shows the same moment on all of them (`show`). Its Network figures follow a second or two
    /// later.
    func refresh() {
        guard visible else { return }
        guard speed == .paused else {
            let sampler = sampler
            Task.detached { await sampler.refresh() }
            return
        }
        stop()
        refreshing = true
        awaitingData = true
        lacksNetwork = false
        sendNeeds()
        update()
    }

    /// The window reports when it starts or stops being visible.
    func setVisible(_ visible: Bool) {
        if self.visible != visible { self.visible = visible }
        update()
    }

    /// Samples while the window is visible and the speed is not Paused. Paused still lets the list get its
    /// numbers: sampling stops after one snapshot.
    private func update() {
        let paused = speed == .paused && !awaitingData
        if visible && !paused { start() } else { stop() }
    }

    /// What the sampler has to read: what the visible page shows or, for Refresh Now while Paused, what any page does.
    private var samplerNeeds: SamplingNeeds {
        guard refreshing else { return needs }
        return .allPages(details: details.values.reduce(into: []) { $0.formUnion($1) })
    }

    private func sendNeeds() {
        let needs = samplerNeeds
        configureSampler { await $0.setNeeds(needs) }
    }

    /// Whether a shown column still waits for `nettop`'s second answer.
    private func awaitsNetwork(_ snapshot: Snapshot) -> Bool {
        samplerNeeds.details.contains(.network) && snapshot.processes.allSatisfy { $0.network == .notRead }
    }

    private func configureSampler(_ change: @escaping @Sendable (Sampler) async -> Void) {
        let sampler = sampler
        let previous = samplerUpdate
        samplerUpdate = Task.detached {
            await previous?.value
            await change(sampler)
        }
    }

    private func start() {
        guard task == nil else { return }
        // `nettop` starts again too: until it has answered, a held list would keep an empty Network column.
        completeSince = .max
        generation += 1
        let generation = generation
        let sampler = sampler
        let latest = latest
        let samplerUpdate = samplerUpdate
        task = Task.detached { [weak self] in
            await samplerUpdate?.value  // the first pass reads only what is shown
            // The sampler serves one stream at a time. A task that `stop()` cancelled while it was still waiting
            // above must not take the stream from the one `start()` made after it; if it did anyway, the stream
            // ends while this task still runs, and this task asks for a new one.
            while !Task.isCancelled {
                for await snapshot in await sampler.snapshots() {
                    if Task.isCancelled { break }
                    latest.value.withLock { $0 = snapshot }
                    let more = await MainActor.run { () -> Bool in
                        // Cancelled while waiting for the main thread: the page now needs another snapshot.
                        guard let self, !Task.isCancelled else { return false }
                        if self.speed == .paused, self.lacksNetwork, let held = self.published {
                            self.published = held.withNetwork(of: snapshot)
                        } else {
                            self.published = snapshot
                            // Paused holds the graphs still: a list opened meanwhile takes one sample of its own.
                            if self.speed != .paused || self.refreshing || self.history.points.isEmpty {
                                self.history.append(snapshot, updateInterval: self.speed.interval ?? .seconds(1))
                            }
                        }
                        BenchMode.updated()
                        self.lacksNetwork = self.awaitsNetwork(snapshot)
                        if self.lacksNetwork { return true }
                        self.awaitingData = false
                        if self.completeSince == .max {
                            self.completeSince = self.published?.completedNanos ?? snapshot.timeNanos
                        }
                        if self.refreshing {
                            self.refreshing = false
                            self.sendNeeds()
                        }
                        return self.speed != .paused
                    }
                    // After the hand-over, so at launch it comes after the window's first frame.
                    UserNames.shared.prepare(for: snapshot.processes)
                    if !more { break }
                }
                if await MainActor.run(body: { self?.speed == .paused }) { break }
            }
            await MainActor.run { self?.taskEnded(generation) }
        }
    }

    /// The task stopped itself (Paused, once the list has numbers) or was cancelled. If the speed changed while
    /// it was stopping, sampling starts again.
    private func taskEnded(_ generation: Int) {
        guard generation == self.generation else { return }
        task = nil
        update()
    }

    private func stop() {
        task?.cancel()
        task = nil
    }

    /// Reads the running apps and publishes them if they changed: those with a Dock icon for grouping, and every
    /// registered app's bundle for the icons.
    ///
    /// The list itself is read here, on the main thread (about 0.7 ms the first time, then 0.01 ms). Apple's header
    /// calls it safe on any thread, but AppKit changes it on the main thread without a lock, and a background read
    /// while an app started crashed TaskMan (2026-12-22, macOS 27.3). The apps' names and paths, the slow part (about
    /// 10 ms), are read in the background.
    private func readApps() {
        let running = NSWorkspace.shared.runningApplications
        appReads += 1
        let read = appReads
        Task.detached(priority: .userInitiated) { [weak self] in
            // TaskMan always counts: it has a Dock icon whenever its window shows, but not while a read runs in the
            // background, and coming back changes no list that would start another read.
            let own = getpid()
            let apps = running.filter { $0.activationPolicy == .regular || $0.processIdentifier == own }.map {
                RunningApp(
                    pid: $0.processIdentifier, name: $0.localizedName ?? "?", bundleID: $0.bundleIdentifier,
                    bundlePath: $0.bundleURL?.path)
            }
            var bundles: [pid_t: String] = [:]
            for app in running {
                if let path = app.bundleURL?.path { bundles[app.processIdentifier] = path }
            }
            await MainActor.run {
                // Reads can finish out of order: an older one never replaces a newer one's list.
                guard let self, read > self.appsPublished else { return }
                self.appsPublished = read
                ProcessIcons.shared.appBundles = bundles
                guard self.apps != apps else { return }
                self.apps = apps
                let pids = Set(apps.map(\.pid))
                self.configureSampler { await $0.setApps(pids) }
            }
        }
    }
}

/// The sidebar's pages, in Windows 11's order, and Settings at its bottom (SPEC 4.0).
enum Page: String, CaseIterable, Identifiable {
    case processes, performance, startupApps, details, settings

    /// The pages in the list, the View menu and Ctrl+Tab. Settings is not among them: it has a place and a key of its
    /// own.
    static let built: [Page] = [.processes, .performance, .startupApps, .details]

    var id: Self { self }

    var title: String {
        switch self {
        case .processes: "Processes"
        case .performance: "Performance"
        case .startupApps: "Startup apps"
        case .details: "Details"
        case .settings: "Settings"
        }
    }

    /// Whether it is a list of processes, which holding Ctrl keeps still.
    var isList: Bool { self == .processes || self == .details }

    var symbol: String {
        switch self {
        case .processes: "square.grid.2x2"
        case .performance: "waveform.path.ecg"
        case .startupApps: "power"
        case .details: "list.bullet"
        case .settings: "gearshape"
        }
    }

    /// What the sampler reads while the page is shown. The Processes page needs coalition totals for its group
    /// rows (SPEC 4.1). The Details page reads the totals too (about 1 ms a pass) without
    /// showing them, so that switching to Processes shows every group's numbers at once.
    func needs(details: ProcessDetails) -> SamplingNeeds {
        switch self {
        case .processes, .details: SamplingNeeds(processes: true, details: details, coalitions: .all)
        case .performance: .performance
        case .startupApps, .settings: .systemOnly
        }
    }
}

/// The sampling task's newest snapshot, readable from the main actor without waiting for it.
private final class LatestSnapshot: Sendable {
    let value = Mutex<Snapshot?>(nil)
}
