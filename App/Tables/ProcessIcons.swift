// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// Icons for processes, as Activity Monitor shows them: every process macOS has registered as an app shows its
/// bundle's icon, whether it has a Dock icon or not (menu-bar apps such as Raycast, agents such as Control Center
/// and BackgroundTaskManagementAgent). Other processes (daemons, helpers such as Claude Helper) show none, as there.
///
/// Icons load off the main thread the first time a row asks for one and are kept by bundle path, so a redraw costs
/// two dictionary lookups. One cache serves both pages; each table registers once to be told when icons arrive
/// or the registered apps change, and redraws the rows it has on hand.
@MainActor
final class ProcessIcons {
    static let shared = ProcessIcons()

    /// Each registered app's bundle by pid, from `LiveModel` (`NSWorkspace.runningApplications`).
    var appBundles: [pid_t: String] = [:] {
        didSet { if appBundles != oldValue { notify() } }
    }

    /// By bundle path.
    private var icons: [String: NSImage] = [:]
    private var loading = Set<String>()
    private var observers: [ObjectIdentifier: Observer] = [:]
    private var notifyPending = false

    private struct Observer {
        weak var owner: AnyObject?
        let changed: @MainActor () -> Void
    }

    /// Calls `changed` when icons arrive or the registered apps change, while `owner` exists.
    func observe(_ owner: AnyObject, changed: @escaping @MainActor () -> Void) {
        observers = observers.filter { $0.value.owner != nil }  // each page that opens makes a new table
        observers[ObjectIdentifier(owner)] = Observer(owner: owner, changed: changed)
    }

    /// The icon of the app running as `pid`, or nil if the process is not a registered app or its icon is not
    /// loaded yet.
    func icon(forPID pid: pid_t) -> NSImage? {
        appBundles[pid].flatMap(icon(forBundle:))
    }

    /// The icon of the app bundle at `path`, or nil until it is loaded.
    func icon(forBundle path: String) -> NSImage? {
        if let icon = icons[path] { return icon }
        guard loading.insert(path).inserted else { return nil }
        Task.detached(priority: .utility) {
            let icon = NSWorkspace.shared.icon(forFile: path)
            icon.size = NSSize(width: 16, height: 16)
            let image = SendableImage(icon)
            await MainActor.run {
                self.icons[path] = image.image
                self.loading.remove(path)
                self.notify()
            }
        }
        return nil
    }

    /// Tells each table once for everything that changes in the same turn of the run loop.
    private func notify() {
        guard !notifyPending else { return }
        notifyPending = true
        DispatchQueue.main.async {
            self.notifyPending = false
            self.observers = self.observers.filter { $0.value.owner != nil }
            for observer in self.observers.values { observer.changed() }
        }
    }
}

/// An image handed from the loading task to the main actor once, never touched by both.
struct SendableImage: @unchecked Sendable {
    let image: NSImage
    init(_ image: NSImage) { self.image = image }
}
