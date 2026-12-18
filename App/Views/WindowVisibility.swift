// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

/// Reports when the window holding this view stops or starts being visible on screen: closed, minimised, on
/// another Space or fully covered. The sampler runs only while it is (AGENTS.md "Architecture rules").
///
/// It reports changes only, not the state when it is added: the window is about to be shown then, and waiting
/// for its first occlusion change would delay the first data (budget P6).
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> VisibilityView {
        let view = VisibilityView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: VisibilityView, context: Context) {
        view.onChange = onChange
    }

    final class VisibilityView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window else { return }
                    self.onChange?(window.occlusionState.contains(.visible))
                }
            }
        }
    }
}
