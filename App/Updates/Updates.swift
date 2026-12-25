// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Observation
import Sparkle
import TaskManKit

/// New versions of TaskMan (SPEC 4.8): looks for one at most once a day, when the user opens the window, and from Check
/// for Updates…; the toolbar and the menu-bar item show what it found.
///
/// Sparkle reads the list of versions (`SUFeedURL`), checks signatures and installs. Its own schedule stays off, as it is
/// a timer that also runs with the window closed, and its updater is made only when there is something to check: most
/// launches never make one.
@MainActor
@Observable
final class Updates: NSObject {
    /// The new version that the last check found, for the notices.
    private(set) var found: String?
    /// Whether TaskMan looks for new versions by itself (Settings).
    private(set) var isAutomatic = UserDefaults.standard.object(forKey: UpdateRules.automaticKey) as? Bool ?? true

    @ObservationIgnored private let window: () -> NSWindow?
    @ObservationIgnored private var updater: SPUUpdater?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private lazy var driver = UpdateDriver { [weak self] in self?.showHomebrew(version: $0) }

    /// - window: the main window while it is on screen, for a sheet.
    init(window: @escaping () -> NSWindow?) {
        self.window = window
        super.init()
        // The notice of an update that has been installed since must not come back.
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        if !BenchMode.isOn, let saved = UserDefaults.standard.string(forKey: UpdateRules.foundKey),
            UpdateRules.isNewer(saved, than: current)
        {
            found = saved
        }
    }

    /// The notices' text. Homebrew's asks for more, so it ends in "…".
    var noticeTitle: String? {
        found.map { "Update to \($0)" + (UpdateInstaller() == .homebrew ? "…" : "") }
    }

    /// False while a check or an update is under way.
    var canCheck: Bool { updater?.canCheckForUpdates ?? true }

    func setAutomatic(_ on: Bool) {
        isAutomatic = on
        UserDefaults.standard.set(on, forKey: UpdateRules.automaticKey)
        if on { windowOpened() }
    }

    /// The window opened, at launch or by the hotkey: looks for an update if the last look is a day old. It waits a few
    /// seconds, so that it takes nothing from the opening window. Benches never reach the network.
    func windowOpened() {
        guard isDue, waiting == nil else { return }
        waiting = Task {
            try? await Task.sleep(for: .seconds(3))
            waiting = nil
            guard isDue, canCheck, (try? started()) != nil else { return }
            updater?.checkForUpdatesInBackground()
        }
    }

    private var isDue: Bool {
        !BenchMode.isOn && isAutomatic
            && UpdateRules.isDue(
                last: UserDefaults.standard.object(forKey: UpdateRules.lastCheckKey) as? Date, now: .now)
    }

    /// TaskMan → Check for Updates…: the answer shows in Sparkle's own window, with what is new.
    func check() { check(installing: false) }

    /// From a notice: one click downloads the update, installs it and opens TaskMan again.
    func install() {
        if let found, UpdateInstaller() == .homebrew { showHomebrew(version: found) } else { check(installing: true) }
    }

    private func check(installing: Bool) {
        guard canCheck else { return }
        do {
            let updater = try started()
            driver.installsAtOnce = installing
            updater.checkForUpdates()
        } catch {
            show(NSAlert(error: error)) { _ in }
        }
    }

    private func started() throws -> SPUUpdater {
        if let updater { return updater }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        try updater.start()
        self.updater = updater
        return updater
    }

    private func setFound(_ version: String?) {
        if found != version { found = version }
        UserDefaults.standard.set(version, forKey: UpdateRules.foundKey)
    }

    // MARK: Homebrew

    private func showHomebrew(version: String) {
        let alert = NSAlert()
        alert.messageText = "TaskMan \(version) is available"
        alert.informativeText =
            "You installed TaskMan with Homebrew, which also updates it. In Terminal, run:\n\n"
            + UpdateInstaller.homebrewCommand
        alert.addButton(withTitle: "Copy Command")
        alert.addButton(withTitle: "Cancel")
        show(alert) { answer in
            guard answer == .alertFirstButtonReturn else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(UpdateInstaller.homebrewCommand, forType: .string)
        }
    }

    /// On the main window, or by itself when that is closed (from the menu-bar item) or already has a sheet.
    private func show(_ alert: NSAlert, answered: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = window(), window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: answered)
        } else {
            NSApp.activate()
            answered(alert.runModal())
        }
    }
}

extension Updates: SPUUpdaterDelegate {
    func updater(
        _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?
    ) {
        guard UpdateRules.counts(checkEndedWith: error) else { return }
        UserDefaults.standard.set(Date.now, forKey: UpdateRules.lastCheckKey)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) { setFound(item.displayVersionString) }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) { setFound(nil) }

    /// Skip This Version, in Sparkle's window: no notice of it either.
    func updater(
        _ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        if choice == .skip { setFound(nil) }
    }
}
