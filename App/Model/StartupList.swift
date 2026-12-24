// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Observation
import Security
import ServiceManagement
import TaskManKit

/// The Startup apps page's list (SPEC 4.4), read in the background when the page opens, when TaskMan becomes active
/// again, on Refresh Now and after a change: nothing watches the folders or launchd.
@MainActor
@Observable
final class StartupList {
    /// - states: those of the row's or item's items at the time: once they differ, the text is out of date.
    struct Problem: Equatable {
        var text: String
        var states: [StartupItem.State]
    }

    /// Nil until the first read.
    private(set) var apps: [StartupApp]?
    /// What each row or item is being turned to, by its ID, while macOS works on it or asks for the password.
    private(set) var changing: [String: Bool] = [:]
    /// Why a row's or item's last change did not work, by its ID.
    private(set) var problems: [String: Problem] = [:]
    /// The rows that show their items.
    var expanded = Set<String>()
    /// Counts up when publishers or icons arrive, so that the rows are drawn again.
    private var arrivals = 0
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var published = 0

    init() {
        Publishers.lookup.observe(self) { [weak self] in self?.arrivals += 1 }
        ProcessIcons.shared.observe(self) { [weak self] in self?.arrivals += 1 }
    }

    func load() { Task { await reload() } }

    private func reload() async {
        reads += 1
        let read = reads
        let apps = await Self.read()
        // An older read never replaces a newer one.
        guard read > published else { return }
        published = read
        if self.apps != apps { self.apps = apps }
        problems = problems.filter { states(of: $0.key) == $0.value.states }
    }

    private func states(of id: String) -> [StartupItem.State] {
        (apps ?? []).flatMap { app in app.items.filter { app.id == id || $0.id == id } }.map(\.state)
    }

    @concurrent
    private nonisolated static func read() async -> [StartupApp] {
        let reader = CoalitionReader()
        let items = StartupItem.withState(
            StartupItem.all(), record: .current(), jobs: LaunchdJobs.loaded(), usage: reader.startupUsage(of:))
        return StartupApp.all(items) {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path
        }
    }

    /// The developer of the first item that names one; nil when unsigned, or not known yet.
    func publisher(of app: StartupApp) -> String? {
        _ = arrivals
        return app.items.lazy.compactMap { $0.file.flatMap { Publishers.lookup.known($0) ?? nil } }.first
    }

    /// The app's icon, or its program's for an item that belongs to none; nil until it is loaded.
    func icon(of app: StartupApp) -> NSImage? {
        _ = arrivals
        return (app.bundle ?? app.items.first?.program).flatMap { ProcessIcons.shared.icon(forBundle: $0) }
    }

    /// Turns `items` on or off.
    /// - id: the row's or item's, whose switch shows it.
    /// - name: for the password dialog.
    func set(_ on: Bool, _ items: [StartupItem], id: String, name: String) {
        // One change at a time: a second would ask for the password over the first's dialog.
        guard changing.isEmpty, !items.isEmpty else { return }
        changing[id] = on
        problems[id] = nil
        Task {
            let outcome = await StartupSwitch.set(on, items, name: name)
            // Also after a failure: some of the items may have changed.
            await reload()
            changing[id] = nil
            let text: String? =
                switch outcome {
                case .done, .cancelled: nil
                case .heldBack:
                    "macOS would not load it. It is probably off in System Settings too: turn it on there first, under "
                        + "Login Items, then here."
                case .failed(let words):
                    words.isEmpty ? "macOS did not change it." : "macOS did not change it: \(words)"
                }
            if let text { problems[id] = Problem(text: text, states: states(of: id)) }
        }
    }
}

/// The jobs launchd has loaded, from Service Management: about 16 ms, and no administrator needed.
///
/// Apple deprecated the call in 10.10 and offers no other way to see jobs that are not the app's own. Called through a
/// protocol, so that every build does not warn about it.
enum LaunchdJobs: LaunchdJobReading {
    static func loaded() -> LoadedJobs {
        let reader: any LaunchdJobReading.Type = Self.self
        return LoadedJobs(user: reader.jobs(system: false), system: reader.jobs(system: true))
    }

    @available(macOS, deprecated: 10.10)
    static func jobs(system: Bool) -> [String: pid_t?]? {
        guard let domain = system ? kSMDomainSystemLaunchd : kSMDomainUserLaunchd,
            let jobs = SMCopyAllJobDictionaries(domain)?.takeRetainedValue() as? [[String: Any]]
        else { return nil }
        return Dictionary(
            jobs.compactMap { job in (job["Label"] as? String).map { ($0, (job["PID"] as? Int).map(pid_t.init)) } },
            uniquingKeysWith: { $1 })
    }
}

private protocol LaunchdJobReading {
    static func jobs(system: Bool) -> [String: pid_t?]?
}

/// Each program's developer, from its code signature, looked up in the background: some take a third of a second. Once for
/// each `ProgramFile`, so an update at the same path is looked up again.
///
/// Here and not in `TaskManKit`, which does not import Security (AGENTS.md).
enum Publishers {
    static let lookup = BackgroundLookup<ProgramFile, String?> { read($0.path) }

    /// What the Details page's Publisher column shows, by the program's path (SPEC 4.2): blank when the program cannot be
    /// read, which says nothing about its signature. Looked at again after a minute, as an update can replace the program;
    /// its signature is read again only if it did.
    static let names = BackgroundLookup<String, String>(lifetime: .seconds(60)) { path in
        guard let file = ProgramFile(path), access(path, R_OK) == 0 else { return "" }
        return lookup.value(file) ?? "Unsigned"
    }

    /// Only a certificate Apple issued counts: anyone can make one that says "Microsoft". The program's own bytes are not
    /// checked, which would mean reading all of it; macOS does that when it runs.
    private static func read(_ program: String) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: program) as CFURL, [], &code) == errSecSuccess, let code,
            isSigned(code, "anchor apple generic")
        else { return nil }
        if isSigned(code, "anchor apple") { return Publisher.name(apple: true, certificate: nil) }
        var information: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        let certificates = (information as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate]
        return Publisher.name(
            apple: false, certificate: certificates?.first.flatMap { SecCertificateCopySubjectSummary($0) as String? })
    }

    private static func isSigned(_ code: SecStaticCode, _ text: String) -> Bool {
        var requirement: SecRequirement?
        SecRequirementCreateWithString(text as CFString, [], &requirement)
        guard let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateExecutable | kSecCSDoNotValidateResources)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
