// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// The main window's content over the app's `LiveModel`.
///
/// Only the Processes tab exists so far. The tab switcher arrives with the second tab (ticket 6); SwiftUI's
/// `TabView` added about 20–50 ms to the first frame (budget P6), so it should be measured against a toolbar control.
struct MainView: View {
    let model: LiveModel

    var body: some View {
        ProcessesView(model: model)
            .frame(minWidth: 640, minHeight: 400)
            // The sampler stops while the window cannot be seen.
            .background(WindowVisibilityReader { $0 ? model.start() : model.stop() })
            .onDisappear { model.stop() }
            .onAppear {
                model.start()
                BenchMode.contentAppeared()
            }
    }
}
