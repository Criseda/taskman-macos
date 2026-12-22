// SPDX-License-Identifier: GPL-3.0-only

/// How much of the sidebar the main window shows (SPEC 4.0), as in Windows 11's Task Manager: its button shrinks it to
/// icons, and it goes away only in a window too narrow for it.
public struct SidebarLayout: Sendable, Equatable {
    public enum Mode: Sendable, Equatable {
        case labels, icons, hidden
    }

    /// What a window of some width has room for.
    enum Room: Equatable {
        case labels, icons, none

        init(width: Double) {
            self = width >= SidebarLayout.labelsWidth ? .labels : width >= SidebarLayout.iconsWidth ? .icons : .none
        }
    }

    /// The narrowest windows that show the names, and the icons.
    public static let labelsWidth = 720.0
    public static let iconsWidth = 640.0

    public private(set) var mode: Mode
    /// The user's choice where there is room for both, kept after a relaunch.
    public private(set) var prefersIcons: Bool
    private var room: Room

    public init(width: Double, prefersIcons: Bool) {
        self.prefersIcons = prefersIcons
        room = Room(width: width)
        mode = Self.usual(room, prefersIcons)
    }

    /// The sidebar changes by itself only when the window becomes wide or narrow enough for another mode, so what the
    /// button did in a narrow window lasts while it is resized a little.
    public mutating func resize(to width: Double) {
        let room = Room(width: width)
        guard room != self.room else { return }
        self.room = room
        mode = Self.usual(room, prefersIcons)
    }

    /// The sidebar button and ⌃⌘S.
    public mutating func toggle() {
        switch room {
        case .labels:
            prefersIcons.toggle()
            mode = Self.usual(room, prefersIcons)
        case .icons: mode = mode == .icons ? .labels : .icons
        case .none: mode = mode == .hidden ? .icons : .hidden
        }
    }

    /// The user dragged the edge of the sidebar with names: shut, or open again.
    public mutating func drag(open: Bool) {
        switch room {
        case .labels:
            prefersIcons = !open
            mode = Self.usual(room, prefersIcons)
        case .icons: mode = open ? .labels : .icons
        case .none: mode = open ? .labels : .hidden
        }
    }

    private static func usual(_ room: Room, _ prefersIcons: Bool) -> Mode {
        switch room {
        case .labels: prefersIcons ? .icons : .labels
        case .icons: .icons
        case .none: .hidden
        }
    }
}
