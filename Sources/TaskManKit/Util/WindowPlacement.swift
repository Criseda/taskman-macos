// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Where the window goes when Summary View shrinks and restores it (SPEC 4.3), in screen coordinates: y grows upwards.
/// With Foundation's rectangle functions: `CGRect`'s own come from CoreGraphics, which this module does not import.
public enum WindowPlacement {
    /// How much of the window's top must be on a screen to drag it by.
    static let handle = NSSize(width: 100, height: 20)

    /// The small window: its top left corner where the full window's was, moved only as far as it takes for all of it,
    /// with the button at its bottom, to be in `area`.
    public static func shrunk(_ full: NSRect, to size: NSSize, in area: NSRect) -> NSRect {
        fitted(NSMakeRect(NSMinX(full), NSMaxY(full) - size.height, size.width, size.height), in: area)
    }

    /// The full window where it was, or on the nearest screen when its top can no longer be reached, as after a display
    /// is unplugged.
    public static func restored(_ frame: NSRect, in areas: [NSRect]) -> NSRect {
        let top = NSMakeRect(NSMinX(frame), NSMaxY(frame) - handle.height, NSWidth(frame), handle.height)
        let reachable = areas.contains {
            let shown = NSIntersectionRect($0, top)
            return NSWidth(shown) >= handle.width && NSHeight(shown) >= handle.height
        }
        guard !reachable, let nearest = areas.min(by: { distance(frame, $0) < distance(frame, $1) }) else {
            return frame
        }
        return fitted(frame, in: nearest)
    }

    private static func fitted(_ frame: NSRect, in area: NSRect) -> NSRect {
        let width = min(NSWidth(frame), NSWidth(area))
        let height = min(NSHeight(frame), NSHeight(area))
        return NSMakeRect(
            min(max(NSMinX(frame), NSMinX(area)), NSMaxX(area) - width),
            // Measured from the top, so a window that loses height keeps its title bar's place.
            min(max(NSMaxY(frame) - height, NSMinY(area)), NSMaxY(area) - height), width, height)
    }

    private static func distance(_ a: NSRect, _ b: NSRect) -> CGFloat {
        hypot(NSMidX(a) - NSMidX(b), NSMidY(a) - NSMidY(b))
    }
}
