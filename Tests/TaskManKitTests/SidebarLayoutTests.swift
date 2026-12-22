// SPDX-License-Identifier: GPL-3.0-only
import Testing

@testable import TaskManKit

@Suite("Sidebar")
struct SidebarLayoutTests {
    @Test(
        "what a window shows when it opens",
        arguments: [
            (960.0, false, SidebarLayout.Mode.labels), (960, true, .icons), (719, false, .icons), (640, true, .icons),
            (639, false, .hidden),
        ])
    func opening(width: Double, prefersIcons: Bool, mode: SidebarLayout.Mode) {
        #expect(SidebarLayout(width: width, prefersIcons: prefersIcons).mode == mode)
    }

    @Test("the button shrinks the sidebar to icons and never hides it where there is room; the choice is kept")
    func button() {
        var layout = SidebarLayout(width: 960, prefersIcons: false)
        layout.toggle()
        #expect(layout.mode == .icons && layout.prefersIcons)
        layout.resize(to: 1_400)
        #expect(layout.mode == .icons)
        layout.toggle()
        #expect(layout.mode == .labels && !layout.prefersIcons)
    }

    @Test("dragging the sidebar shut leaves the icons, and is the user's choice")
    func dragging() {
        var layout = SidebarLayout(width: 960, prefersIcons: false)
        layout.drag(open: false)
        #expect(layout.mode == .icons && layout.prefersIcons)
        layout.drag(open: true)
        #expect(layout.mode == .labels && !layout.prefersIcons)
        layout.resize(to: 610)
        layout.drag(open: false)
        #expect(layout.mode == .hidden)
    }

    @Test("a narrow window shrinks, then hides the sidebar; widening it brings the user's choice back")
    func resizing() {
        var layout = SidebarLayout(width: 960, prefersIcons: false)
        layout.resize(to: 700)
        #expect(layout.mode == .icons)
        layout.resize(to: 610)
        #expect(layout.mode == .hidden)
        layout.resize(to: 960)
        #expect(layout.mode == .labels && !layout.prefersIcons)
    }

    @Test("in a narrow window the button's effect lasts until the window has other room, and is not the user's choice")
    func narrow() {
        var layout = SidebarLayout(width: 610, prefersIcons: false)
        layout.toggle()
        #expect(layout.mode == .icons)
        layout.resize(to: 620)
        #expect(layout.mode == .icons)
        layout.toggle()
        #expect(layout.mode == .hidden)
        layout.resize(to: 700)
        layout.toggle()
        #expect(layout.mode == .labels)
        layout.resize(to: 960)
        #expect(layout.mode == .labels && !layout.prefersIcons)
    }
}
