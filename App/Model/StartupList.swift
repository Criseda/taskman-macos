// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Observation
import Security
import TaskManKit

/// The Startup apps page's list (SPEC 4.4), read in the background when the page opens, when TaskMan becomes active
/// again and on Refresh Now: nothing watches the folders.
@MainActor
@Observable
final class StartupList {
    /// Nil until the first read.
    private(set) var items: [StartupItem]?
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var published = 0

    func load() {
        reads += 1
        let read = reads
        Task {
            let items = await Self.read()
            // An older read never replaces a newer one.
            guard read > published else { return }
            published = read
            if self.items != items { self.items = items }
        }
    }

    @concurrent
    private nonisolated static func read() async -> [StartupItem] { StartupItem.all() }
}

/// Each program's developer, from its code signature, looked up in the background: some take a third of a second. Once for
/// each `ProgramFile`, so an update at the same path is looked up again.
///
/// Here and not in `TaskManKit`, which does not import Security (AGENTS.md).
enum Publishers {
    static let lookup = BackgroundLookup<ProgramFile, String?> { read($0.path) }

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
