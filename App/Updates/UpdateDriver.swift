// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Sparkle
import TaskManKit

/// What the user sees of an update: Sparkle's standard windows, except that a check TaskMan made by itself opens none
/// (the notices tell of it), a notice installs with one click, and Homebrew's copy is never replaced (SPEC 4.8).
@MainActor
final class UpdateDriver: NSObject, SPUUserDriver {
    /// Set by a notice's click: the update found is installed without asking again.
    var installsAtOnce = false

    private let standard = SPUStandardUserDriver(hostBundle: .main, delegate: nil)
    private let showHomebrew: (String) -> Void
    private let willQuit: () -> Void

    /// - willQuit: called just before Sparkle asks TaskMan to quit for the new version.
    init(showHomebrew: @escaping (String) -> Void, willQuit: @escaping () -> Void) {
        self.showHomebrew = showHomebrew
        self.willQuit = willQuit
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        if !state.userInitiated {
            reply(.dismiss)
        } else if UpdateInstaller() == .homebrew {
            standard.dismissUpdateInstallation()  // closes "Checking for updates…"
            reply(.dismiss)
            showHomebrew(appcastItem.displayVersionString)
        } else if installsAtOnce, !appcastItem.isInformationOnlyUpdate {
            standard.dismissUpdateInstallation()
            reply(.install)
        } else {
            standard.showUpdateFound(with: appcastItem, state: state, reply: reply)
        }
    }

    /// The user has already chosen to install it, in a notice or in Sparkle's window: no second question.
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        willQuit()
        reply(.install)
    }

    /// Never asked: `SUEnableAutomaticChecks` is set, and TaskMan has its own switch in Settings.
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    // MARK: Sparkle's own windows

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        standard.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        standard.showUpdateReleaseNotes(with: downloadData)
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        standard.showUpdateReleaseNotesFailedToDownloadWithError(error)
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        standard.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        standard.showUpdaterError(error, acknowledgement: acknowledgement)
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        standard.showDownloadInitiated(cancellation: cancellation)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        standard.showDownloadDidReceiveExpectedContentLength(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) { standard.showDownloadDidReceiveData(ofLength: length) }

    func showDownloadDidStartExtractingUpdate() { standard.showDownloadDidStartExtractingUpdate() }

    func showExtractionReceivedProgress(_ progress: Double) { standard.showExtractionReceivedProgress(progress) }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        standard.showInstallingUpdate(
            withApplicationTerminated: applicationTerminated, retryTerminatingApplication: retryTerminatingApplication)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        standard.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
    }

    func dismissUpdateInstallation() { standard.dismissUpdateInstallation() }

    func showUpdateInFocus() { standard.showUpdateInFocus() }
}
