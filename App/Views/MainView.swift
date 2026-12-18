// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// The main window's content. Empty until the tabs arrive (tickets 5–9).
struct MainView: View {
    var body: some View {
        Color.clear
            .frame(minWidth: 640, minHeight: 400)
            .onAppear { BenchMode.contentAppeared() }
    }
}
