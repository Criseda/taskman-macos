// SPDX-License-Identifier: GPL-3.0-only
// Spike 4: can Sparkle 2 update an ad-hoc signed app? Version 1 checks a local appcast, and a user
// driver that answers "yes" to every step downloads, installs and relaunches version 2 with no clicks.
// The driver script then checks what is on disk.
import AppKit
import Sparkle

func log(_ s: String) { print(s); fflush(stdout) }

final class AutoAcceptDriver: NSObject, SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) { log("checking") }
    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        log("found \(appcastItem.displayVersionString)"); reply(.install)
    }
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}
    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) { log("no update: \(error.localizedDescription)"); acknowledgement() }
    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) { log("ERROR: \(error)"); acknowledgement() }
    func showDownloadInitiated(cancellation: @escaping () -> Void) { log("downloading") }
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}
    func showDownloadDidReceiveData(ofLength length: UInt64) {}
    func showDownloadDidStartExtractingUpdate() { log("extracting") }
    func showExtractionReceivedProgress(_ progress: Double) {}
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) { log("ready; installing"); reply(.install) }
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) { log("installing (terminated: \(applicationTerminated))") }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { log("installed, relaunched: \(relaunched)"); acknowledgement() }
    func showUpdateInFocus() {}
    func dismissUpdateInstallation() {}
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    var updater: SPUUpdater!
    let driver = AutoAcceptDriver()
    func applicationDidFinishLaunching(_ n: Notification) {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        log("running version \(version) pid=\(getpid())")
        guard version == "1.0" else { return }
        updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: nil)
        do { try updater.start() } catch { log("ERROR starting updater: \(error)"); return }
        updater.checkForUpdates()
    }
}

@main @MainActor enum Spike {
    static let delegate = Delegate()
    static func main() { NSApplication.shared.delegate = delegate; NSApplication.shared.setActivationPolicy(.accessory); NSApplication.shared.run() }
}
