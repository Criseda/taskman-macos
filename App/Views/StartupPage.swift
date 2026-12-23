// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import ServiceManagement
import SwiftUI

/// The Startup apps page (SPEC 4.4). Read-only: macOS lets no app turn another's startup items on or off, nor see which
/// are off.
struct StartupPage: View {
    let window: WindowModel
    let endTasks: EndTasks

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("System Settings shows which of these are turned off, and the apps that open at login.")
                    .foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 0)
                Button("Open in System Settings") { SMAppService.openSystemSettingsLoginItems() }
                    .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            if window.startup.items?.isEmpty == true {
                ContentUnavailableView(
                    "No Startup Apps", systemImage: Page.startupApps.symbol,
                    description: Text("No app has installed a program that macOS starts by itself.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                StartupTable(items: window.startup.items ?? [], query: window.query, endTasks: endTasks)
            }
        }
        .onAppear { window.startup.load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            window.startup.load()
        }
    }
}
