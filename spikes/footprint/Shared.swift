// SPDX-License-Identifier: GPL-3.0-only
// Spike 3 shared parts: a representative window (SwiftUI tabs + a 1,000-row NSTableView),
// a menu-bar item and a Carbon hotkey, as the real app will have.
import AppKit
import Carbon.HIToolbox
import SwiftUI

final class TableModel: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let rows = (0..<1000).map { "process-\($0)" }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? {
            let f = NSTextField(labelWithString: ""); f.identifier = id; return f }()
        cell.stringValue = "\(rows[row])  \(tableColumn?.title ?? "")"
        return cell
    }
}

struct Table: NSViewRepresentable {
    func makeCoordinator() -> TableModel { TableModel() }
    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        for t in ["Name", "PID", "CPU", "Memory"] { let c = NSTableColumn(identifier: .init(t)); c.title = t; table.addTableColumn(c) }
        table.dataSource = context.coordinator; table.delegate = context.coordinator
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
        return scroll
    }
    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}

struct ContentView: View {
    var body: some View {
        TabView {
            Table().tabItem { Text("Processes") }
            Text("Performance").tabItem { Text("Performance") }
        }
        .frame(minWidth: 700, minHeight: 500)
    }
}

final class Background {
    var statusItem: NSStatusItem?
    var hotKey: EventHotKeyRef?
    func install(show: @escaping () -> Void) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.title = "TM"
        let menu = NSMenu(); menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
        RegisterEventHotKey(UInt32(kVK_Escape), UInt32(controlKey | shiftKey), EventHotKeyID(signature: 0x544D414E, id: 1),
                            GetApplicationEventTarget(), 0, &hotKey)
    }
}

/// Logs the footprint phases to stdout so the driver script knows when to measure.
func phase(_ s: String) { print("PHASE \(s) pid=\(getpid())"); fflush(stdout) }
